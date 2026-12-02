import Foundation
import AlphaSubCore
import AlphaSubDCPRead

// MARK: - Updating a package that is already on disk
//
// Most edits after an import do not touch a single frame of essence: a
// distributor is corrected, a rating added, a marker moved, the luminance the
// grade was made for written down. Re-exporting the whole package for that
// copies gigabytes to change forty characters of XML, and — because a new
// export means new asset ids — produces a DIFFERENT package, which then has to
// be re-delivered rather than corrected.
//
// This rewrites the XML in place. The CPL keeps its Id, the essence is not
// touched, and the PKL and ASSETMAP are patched to match the CPL's new hash and
// size. What comes out is the same package, corrected.
//
// "Patched" means the bytes that had to change and no others. The PKL and the
// ASSETMAP belong to whoever made the package; they used to be parsed and
// written back out, which re-indented them, declared them `standalone="yes"`
// (easyDCP: "it shall be set to 'no'") and dropped their final newline — and
// the PKL that came out was a different size from the one the ASSETMAP still
// described, which is a package a server may refuse to ingest.
//
// It refuses whenever that description would stop being true — see
// `eligibility`. The cases it refuses are exactly the cases that need a real
// export, and saying so is the point: an "update" that quietly rewrapped a
// feature would be a worse feature than not having one.

public enum DCPPackageUpdater {

    // MARK: What an update can and cannot do

    public struct Eligibility: Equatable, Sendable {
        /// Empty means the package can be updated in place.
        public var blockers: [String]
        public var canUpdate: Bool { blockers.isEmpty }

        public init(blockers: [String] = []) { self.blockers = blockers }
    }

    /// Facts about the package on disk and the project in front of it, kept as
    /// plain values so the rule is testable without a package.
    public struct Situation: Sendable {
        /// The imported package's root, if the project still knows it.
        public var packageURL: URL?
        /// Whether that folder exists and can be written to.
        public var packageIsWritable: Bool
        /// A CPL in the package carries a `<Signature>`.
        public var packageIsSigned: Bool
        /// A signing chain is available to re-sign what we rewrite.
        public var signerAvailable: Bool
        /// The project asks for essence this package does not already contain —
        /// an authored subtitle, a re-assigned asset, a generated sound track.
        public var essenceWouldChange: Bool
        /// The composition's CPL name differs from the one on disk.
        public var cplNameChanged: Bool
        /// Reels were added, removed or reordered since the import.
        public var reelStructureChanged: Bool

        public init(packageURL: URL? = nil,
                    packageIsWritable: Bool = false,
                    packageIsSigned: Bool = false,
                    signerAvailable: Bool = false,
                    essenceWouldChange: Bool = false,
                    cplNameChanged: Bool = false,
                    reelStructureChanged: Bool = false) {
            self.packageURL = packageURL
            self.packageIsWritable = packageIsWritable
            self.packageIsSigned = packageIsSigned
            self.signerAvailable = signerAvailable
            self.essenceWouldChange = essenceWouldChange
            self.cplNameChanged = cplNameChanged
            self.reelStructureChanged = reelStructureChanged
        }
    }

    /// Why this project can or cannot be written back into its own package.
    ///
    /// Each blocker names the thing to do instead, because "cannot update" on
    /// its own leaves an operator with a correction they cannot deliver.
    public static func eligibility(_ situation: Situation) -> Eligibility {
        var blockers: [String] = []

        if situation.packageURL == nil {
            blockers.append(String(localized: "This project was not opened from a DCP on disk, so there is no package to update. Export it instead."))
        } else if !situation.packageIsWritable {
            blockers.append(String(localized: "The package folder can't be written to. Check its permissions, or that the drive isn't mounted read-only."))
        }
        if situation.essenceWouldChange {
            blockers.append(String(localized: "This project changes the essence — an authored subtitle, a re-assigned asset or generated sound. That needs a full export, which writes new track files."))
        }
        if situation.reelStructureChanged {
            blockers.append(String(localized: "The reel list has changed since this package was opened. A different reel structure is a different composition — export it as a new package."))
        }
        if situation.cplNameChanged {
            blockers.append(String(localized: "The composition's name has changed. The name is the package's identity, so a renamed CPL belongs in a new package rather than over the old one."))
        }
        if situation.packageIsSigned && !situation.signerAvailable {
            blockers.append(String(localized: "This package is signed and no signing certificate is available, so rewriting its XML would leave it unsigned. Add a certificate in Preferences, or export a new package."))
        }
        return Eligibility(blockers: blockers)
    }

    // MARK: Performing the update

    public struct Result: Sendable {
        /// Files actually rewritten, in the order they were written.
        public var updated: [URL]
        public var warnings: [String]

        public init(updated: [URL] = [], warnings: [String] = []) {
            self.updated = updated
            self.warnings = warnings
        }
    }

    public enum UpdateError: LocalizedError {
        case notEligible([String])
        case cplNotFound(UUID)
        case malformed(String)

        public var errorDescription: String? {
            switch self {
            case .notEligible(let reasons):
                return reasons.joined(separator: "\n")
            case .cplNotFound(let id):
                return String(localized: "The CPL \(id.uuidString) is not in this package any more — it may have been moved or replaced since it was opened.")
            case .malformed(let what):
                return String(localized: "This package's \(what) could not be read, so it can't be updated safely. Export a new package instead.")
            }
        }
    }

    /// One CPL's new XML, already built by the caller (which knows how to make
    /// a CPL) and identified by the Id it must keep.
    public struct CPLUpdate: Sendable {
        public let cplID: UUID
        public let xml: Data

        public init(cplID: UUID, xml: Data) {
            self.cplID = cplID
            self.xml = xml
        }
    }

    /// Rewrites each CPL in place, then patches the PKL and ASSETMAP entries
    /// that describe them.
    ///
    /// Essence files are never opened: their hashes in the PKL still describe
    /// them, and re-hashing a feature to change a CPL would defeat the purpose.
    @discardableResult
    public static func update(packageURL: URL,
                              cpls: [CPLUpdate],
                              signer: DCPSigner? = nil,
                              scratch: URL? = nil) throws -> Result {
        var result = Result()
        let root = try packageRoot(packageURL)
        let scratchDir = scratch ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-update-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { if scratch == nil { try? FileManager.default.removeItem(at: scratchDir) } }

        for update in cpls {
            guard let cplURL = try locateCPL(id: update.cplID, in: root) else {
                throw UpdateError.cplNotFound(update.cplID)
            }
            var data = update.xml
            if let signer {
                data = DCPPackageWriter.signedXMLData(data, signer: signer, scratch: scratchDir)
            }
            // After signing: whitespace past the root element is outside what
            // the signature covers. easyDCP warns about a file without one.
            data = endingWithNewline(data)
            try data.write(to: cplURL)
            result.updated.append(cplURL)

            let hash = try DCPPackageWriter.fileHashB64(cplURL)
            let size = fileSize(cplURL) ?? data.count

            // The CPL's own entry, then one more per PKL that was rewritten:
            // patching a PKL changes ITS size, and the ASSETMAP states that
            // size too. Leaving it was the "altered after the package was
            // created" error on every updated package.
            var lengths: [(id: UUID, size: Int)] = [(update.cplID, size)]
            let pkls = try patchPKLs(root: root, assetID: update.cplID, hash: hash, size: size,
                                     signer: signer, scratch: scratchDir)
            if pkls.isEmpty {
                result.warnings.append(String(localized: "This package's PKL doesn't list \(cplURL.lastPathComponent), so its hash was left as it was. Validate the package before delivering it."))
            }
            for pkl in pkls {
                result.updated.append(pkl.url)
                if let id = pkl.id, let pklSize = fileSize(pkl.url) {
                    lengths.append((id, pklSize))
                }
            }
            if let map = try patchAssetMap(root: root, lengths: lengths) {
                result.updated.append(map)
            }
        }
        // The same file can be patched once per CPL; report each one once.
        var seen = Set<URL>()
        result.updated = result.updated.filter { seen.insert($0).inserted }
        return result
    }

    // MARK: Package layout

    static func packageRoot(_ url: URL) throws -> URL {
        let fm = FileManager.default
        for name in ["ASSETMAP.xml", "ASSETMAP"] where fm.fileExists(atPath: url.appendingPathComponent(name).path) {
            return url
        }
        // A CPL was handed over rather than the folder — but only a FILE gets
        // that benefit. Climbing out of a directory would let any folder inside
        // a package resolve to the package, so pointing at the wrong one would
        // silently update the right one.
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
            let parent = url.deletingLastPathComponent()
            for name in ["ASSETMAP.xml", "ASSETMAP"]
            where fm.fileExists(atPath: parent.appendingPathComponent(name).path) {
                return parent
            }
        }
        throw UpdateError.malformed("ASSETMAP")
    }

    /// The file in `root` whose CompositionPlaylist Id is `id`.
    ///
    /// Found by reading the Ids rather than by filename: a package may name its
    /// CPL anything, and matching on "_CPL.xml" would quietly skip one that
    /// does not.
    static func locateCPL(id: UUID, in root: URL) throws -> URL? {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.lowercased().hasSuffix(".xml") {
            let url = root.appendingPathComponent(name)
            guard let doc = try? UntrustedXML.document(contentsOf: url),
                  let rootElem = doc.rootElement(),
                  rootElem.localName == "CompositionPlaylist",
                  let idText = firstText(rootElem, local: "Id"),
                  parseURN(idText) == id
            else { continue }
            return url
        }
        return nil
    }

    // MARK: Patching

    /// Replaces one asset's Hash and Size in every PKL that lists it. Returns
    /// the files written, each with the PackingList Id the ASSETMAP knows it
    /// by; empty when no PKL lists that asset.
    static func patchPKLs(root: URL, assetID: UUID, hash: String, size: Int,
                          signer: DCPSigner?, scratch: URL) throws -> [(url: URL, id: UUID?)] {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
        var written: [(url: URL, id: UUID?)] = []
        for name in names where name.lowercased().hasSuffix(".xml") {
            let url = root.appendingPathComponent(name)
            guard let original = try? Data(contentsOf: url),
                  let doc = try? UntrustedXML.document(data: original),
                  let rootElem = doc.rootElement(),
                  rootElem.localName == "PackingList",
                  assetElement(withID: assetID, in: rootElem) != nil
            else { continue }
            let pklID = firstText(rootElem, local: "Id").flatMap(parseURN)
            let values = [("Hash", hash), ("Size", String(size))]
            let isSigned = firstChild(rootElem, local: "Signature") != nil
                || firstChild(rootElem, local: "Signer") != nil

            var data: Data
            if !isSigned, let patched = patchedInPlace(original, assetID: assetID, set: values) {
                data = patched
            } else {
                // A signature over the old bytes describes a document that no
                // longer exists; drop it and re-sign, or the package would
                // ship a PKL whose signature fails. That is a rewrite of the
                // document whichever way it is done, so it goes through the
                // parser — which is also where a PKL whose text could not be
                // patched unambiguously ends up.
                guard let asset = assetElement(withID: assetID, in: rootElem) else { continue }
                setChildText(asset, local: "Hash", to: hash)
                setChildText(asset, local: "Size", to: String(size))
                removeChildren(rootElem, local: "Signer")
                removeChildren(rootElem, local: "Signature")
                data = serialized(doc, like: original)
                if let signer {
                    data = DCPPackageWriter.signedXMLData(data, signer: signer, scratch: scratch)
                    data = matchingFinalNewline(data, of: original)
                }
            }
            try data.write(to: url)
            written.append((url, pklID))
        }
        return written
    }

    /// Updates the chunk Length of each listed asset in the ASSETMAP.
    static func patchAssetMap(root: URL, lengths: [(id: UUID, size: Int)]) throws -> URL? {
        let fm = FileManager.default
        for name in ["ASSETMAP.xml", "ASSETMAP"] {
            let url = root.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path),
                  let original = try? Data(contentsOf: url),
                  let doc = try? UntrustedXML.document(data: original),
                  let rootElem = doc.rootElement()
            else { continue }
            let listed = lengths.filter { assetElement(withID: $0.id, in: rootElem) != nil }
            guard !listed.isEmpty else { continue }

            var data: Data? = original
            for entry in listed {
                guard let asset = assetElement(withID: entry.id, in: rootElem) else { continue }
                // Length is optional in the schema; only touch it when it is
                // there, and only inside this asset's own chunk.
                guard let chunk = descendants(of: asset, local: "Chunk").first,
                      firstChild(chunk, local: "Length") != nil else { continue }
                setChildText(chunk, local: "Length", to: String(entry.size))
                data = data.flatMap {
                    patchedInPlace($0, assetID: entry.id, set: [("Length", String(entry.size))])
                }
            }
            try (data ?? serialized(doc, like: original)).write(to: url)
            return url
        }
        return nil
    }

    // MARK: Changing a value without rewriting the document

    /// `data` with the text of the named children of one `<Asset>` replaced,
    /// and every other byte as it was. nil when the document is not UTF-8 or
    /// the asset or one of the children cannot be found unambiguously — the
    /// caller then falls back to the parser.
    ///
    /// The one other thing it changes is a `standalone="yes"` declaration,
    /// which earlier versions of this updater wrote into every PKL and
    /// ASSETMAP they touched: updating such a package again repairs it.
    static func patchedInPlace(_ data: Data, assetID: UUID,
                               set values: [(child: String, value: String)]) -> Data? {
        guard let source = String(data: data, encoding: .utf8) else { return nil }
        let text = NSMutableString(string: source)
        let name = "(?:[A-Za-z_][\\w.-]*:)?"
        let id = NSRegularExpression.escapedPattern(for: assetID.uuidString)

        for (child, value) in values {
            // Located afresh for each value: the previous one moved the text.
            guard let assets = try? NSRegularExpression(
                    pattern: "<(\(name))Asset(?:\\s[^>]*)?>.*?</\\1Asset>",
                    options: [.dotMatchesLineSeparators]),
                  let idOfAsset = try? NSRegularExpression(
                    pattern: "<(\(name))Id(?:\\s[^>]*)?>\\s*(?:urn:uuid:)?\(id)\\s*</\\1Id>",
                    options: [.caseInsensitive]),
                  let field = try? NSRegularExpression(
                    pattern: "(<(\(name))\(child)(?:\\s[^>]*)?>)[^<]*(</\\2\(child)>)")
            else { return nil }

            let whole = NSRange(location: 0, length: text.length)
            let matching = assets.matches(in: text as String, range: whole).filter {
                idOfAsset.firstMatch(in: text as String, range: $0.range) != nil
            }
            // Two assets under one Id is a package this cannot describe.
            guard matching.count == 1, let asset = matching.first,
                  let hit = field.firstMatch(in: text as String, range: asset.range)
            else { return nil }
            let open = text.substring(with: hit.range(at: 1))
            let close = text.substring(with: hit.range(at: 3))
            text.replaceCharacters(in: hit.range, with: open + xmlEscaped(value) + close)
        }

        var result = text as String
        if let declaration = xmlDeclaration(of: result), declaration.contains("standalone") {
            let repaired = declaration
                .replacingOccurrences(of: "standalone=\"yes\"", with: "standalone=\"no\"")
                .replacingOccurrences(of: "standalone='yes'", with: "standalone='no'")
            result = repaired + result.dropFirst(declaration.count)
        }

        // What was asked for is what a parser now reads — or this did not work.
        let patched = Data(result.utf8)
        guard let doc = try? UntrustedXML.document(data: patched),
              let root = doc.rootElement(),
              let asset = assetElement(withID: assetID, in: root) else { return nil }
        for (child, value) in values {
            guard descendants(of: asset, local: child).first?.stringValue == value else { return nil }
        }
        return patched
    }

    /// A parsed document written back out, keeping what the parser would
    /// otherwise change about a file it did not write: the XML declaration
    /// (`XMLDocument` declares every document `standalone="yes"`) and whether
    /// the file ends with a newline.
    static func serialized(_ doc: XMLDocument, like original: Data) -> Data {
        var text = String(decoding: doc.xmlData(options: [.nodePrettyPrint]), as: UTF8.self)
        let written = xmlDeclaration(of: text)
        let source = String(data: original, encoding: .utf8).flatMap(xmlDeclaration(of:))
        let declaration = (source ?? "<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
            .replacingOccurrences(of: "standalone=\"yes\"", with: "standalone=\"no\"")
            .replacingOccurrences(of: "standalone='yes'", with: "standalone='no'")
        if let written {
            text = declaration + text.dropFirst(written.count)
        } else {
            text = declaration + "\n" + text
        }
        return matchingFinalNewline(Data(text.utf8), of: original)
    }

    /// The `<?xml … ?>` that opens `text`, when it opens with one.
    static func xmlDeclaration(of text: String) -> String? {
        let body = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        guard body.hasPrefix("<?xml"), let end = body.range(of: "?>") else { return nil }
        let declaration = String(body[..<end.upperBound])
        return text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" + declaration : declaration
    }

    static func endingWithNewline(_ data: Data) -> Data {
        data.last == 0x0A ? data : data + Data([0x0A])
    }

    /// `data`, ending with a newline exactly when `original` did.
    static func matchingFinalNewline(_ data: Data, of original: Data) -> Data {
        guard original.last == 0x0A else { return data }
        return endingWithNewline(data)
    }

    static func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    static func xmlEscaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Small XML helpers
    //
    // Local rather than shared with the reader: the reader's are private to it,
    // and an updater that has to reach into another type's internals to patch a
    // document is one refactor away from silently writing the wrong element.

    static func assetElement(withID id: UUID, in root: XMLElement) -> XMLElement? {
        for asset in descendants(of: root, local: "Asset") {
            guard let idText = firstText(asset, local: "Id"), parseURN(idText) == id else { continue }
            return asset
        }
        return nil
    }

    static func descendants(of element: XMLElement, local: String) -> [XMLElement] {
        var found: [XMLElement] = []
        for child in element.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            if el.localName == local { found.append(el) }
            found.append(contentsOf: descendants(of: el, local: local))
        }
        return found
    }

    static func firstChild(_ element: XMLElement, local: String) -> XMLElement? {
        (element.children ?? []).compactMap { $0 as? XMLElement }
            .first { $0.localName == local }
    }

    static func firstText(_ element: XMLElement, local: String) -> String? {
        firstChild(element, local: local)?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func setChildText(_ element: XMLElement, local: String, to value: String) {
        firstChild(element, local: local)?.stringValue = value
    }

    static func removeChildren(_ element: XMLElement, local: String) {
        for child in (element.children ?? []).compactMap({ $0 as? XMLElement })
        where child.localName == local {
            child.detach()
        }
    }

    static func parseURN(_ text: String) -> UUID? {
        UUID(uuidString: text.replacingOccurrences(of: "urn:uuid:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
