import Foundation
import AlphaSubCore
import CryptoKit

// MARK: - Portable content-key bundle (the encryption failsafe)
//
// When AlphaSub encrypts a DCP, the AES content keys exist only inside the
// export at that moment. If they are lost, the encrypted DCP is unrecoverable
// — no KDM can ever be issued. This bundle persists everything needed to
// issue a KDM LATER, from ANY workstation, independent of the signer
// certificate or system state: the CPL id, every asset's KeyId + AES key,
// and the composition identity.
//
// It is deliberately plain JSON (not tied to our cert or Keychain). Treat it
// as SECRET — anyone with it can decrypt the DCP. AlphaSub writes it next to
// the package and to a keystore under Application Support, and never deletes
// it automatically.

public struct DCPKeyBundle: Codable, Sendable {
    public struct Key: Codable, Sendable {
        public var keyType: String       // "MDIK" — MXF Deciphering/Intra key
        public var keyID: String         // urn:uuid
        public var keyHex: String        // 32 hex chars (the AES-128 key)
        public var cplID: String         // urn:uuid of the owning CPL
        public var assetID: String       // urn:uuid of the encrypted asset

        // The three below exist so a bundle can be written back out as a
        // .dcpdig, whose shape is Composition → Reel → asset. Our own model is
        // a flat list of keys, which loses the reel each asset sits on and the
        // names the digest puts beside them.
        //
        // All optional, and decoded as such: every .keys.json written before
        // this existed has none of them, and a bundle that cannot be re-read
        // is a package that cannot be unlocked.

        /// urn:uuid of the reel this asset belongs to.
        public var reelID: String?
        /// The asset's AnnotationText, e.g. "reel1" or "ExampleFilm_EN".
        public var annotationText: String?
        /// The owning CPL's ContentTitleText.
        public var cplName: String?

        public init(keyType: String = "MDIK", keyID: UUID, keyHex: String,
                    cplID: UUID, assetID: UUID,
                    reelID: UUID? = nil, annotationText: String? = nil,
                    cplName: String? = nil) {
            self.keyType = keyType
            self.keyID = "urn:uuid:\(keyID.uuidString.lowercased())"
            self.keyHex = keyHex
            self.cplID = "urn:uuid:\(cplID.uuidString.lowercased())"
            self.assetID = "urn:uuid:\(assetID.uuidString.lowercased())"
            self.reelID = reelID.map { "urn:uuid:\($0.uuidString.lowercased())" }
            self.annotationText = annotationText
            self.cplName = cplName
        }
    }

    /// The element name a key type takes inside a `.dcpdig` reel, and back.
    ///
    /// The Fraunhofer shape has elements for picture, sound and subtitle
    /// only. Auxiliary-data (MDEK, e.g. immersive sound) and forensic-marking
    /// (FMIK, FMAK) keys — which DKDMs carry and KDMs re-issued from them need
    /// — get elements of their own in OUR namespace; they used to be written
    /// as MainPicture and came back as picture keys, or were lost beside the
    /// real picture key. The easyDCP copy has no element for them and leaves
    /// them out.
    static let digestElements: [(element: String, keyType: String)] = [
        ("MainPicture", "MDIK"), ("MainSound", "MDAK"), ("MainSubtitle", "MDSK"),
        ("MainAuxData", "MDEK"), ("ForensicMarkingPicture", "FMIK"), ("ForensicMarkingSound", "FMAK"),
    ]

    static func digestElement(forKeyType type: String) -> String {
        digestElements.first { $0.keyType == type }?.element ?? "MainPicture"
    }

    public var formatVersion: Int
    public var packageName: String
    public var contentTitle: String
    public var createdISO8601: String
    public var keys: [Key]
    /// Whether the package is InterOp rather than SMPTE — the digest states
    /// both, and a reader that trusts it should be told the truth. Optional
    /// because bundles written before this defaulted to nothing; nil is read
    /// as SMPTE, which every package this app writes has been.
    public var isInterop: Bool?

    public init(packageName: String, contentTitle: String,
                createdISO8601: String, keys: [Key], isInterop: Bool? = nil) {
        self.formatVersion = 1
        self.packageName = packageName
        self.contentTitle = contentTitle
        self.createdISO8601 = createdISO8601
        self.keys = keys
        self.isInterop = isInterop
    }

    // MARK: Validation
    //
    // A key file is a list of strings someone else wrote. Only `packageName`
    // used to be cleaned: a KeyId with a trailing space was a different key
    // to the conflict test and the same key to every reader, and a `keyHex`
    // holding markup was written straight into the keystore digest and into
    // KDMs signed by the operator (security review 2026-12-02, M-1). Every
    // entry is now checked on load and before anything is written, and a
    // file with one bad entry is refused whole — never merged.

    /// The ST 430-1 key types. This package writes MDIK (picture), MDAK
    /// (sound) and MDSK (subtitle); a KDM from elsewhere may also carry
    /// auxiliary-data (MDEK) and forensic-marking (FMIK, FMAK) keys.
    public static let keyTypes: Set<String> = ["MDIK", "MDAK", "MDSK", "MDEK", "FMIK", "FMAK"]

    /// What is wrong with one entry of a refused key file.
    public enum EntryProblem: Sendable, Equatable {
        /// `field` (KeyId, CPL id, asset id, reel id) is not a UUID.
        case notAUUID(field: String)
        /// The key is not exactly 32 hexadecimal digits.
        case notAnAESKey
        /// The key type is none of `keyTypes`.
        case unknownKeyType(String)
        /// The file gives this KeyId a second, different key.
        case twoValues(keyID: UUID)

        public var localizedDescription: String {
            switch self {
            case .notAUUID(let field):
                return String(localized: "its \(field) is not a UUID")
            case .notAnAESKey:
                return String(localized: "its content key is not 32 hexadecimal digits")
            case .unknownKeyType(let type):
                return String(localized: "its key type “\(type)” is not one of MDIK, MDAK, MDSK, MDEK, FMIK, FMAK")
            case .twoValues(let keyID):
                return String(localized: "it gives key \(keyID.uuidString.lowercased()) a second, different value")
            }
        }
    }

    /// The UUID in `text`, however it is spelled: surrounding white space,
    /// `urn:uuid:` in any case or none, upper or lower case digits. nil for
    /// anything else, trailing characters included.
    public static func canonicalUUID(_ text: String) -> UUID? {
        var v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.lowercased().hasPrefix("urn:uuid:") { v = String(v.dropFirst(9)) }
        guard v.count == 36 else { return nil }
        return UUID(uuidString: v)
    }

    private static let hexDigits = CharacterSet(charactersIn: "0123456789abcdef")

    /// `text` without the characters XML 1.0 cannot carry (most C0 controls,
    /// U+FFFE, U+FFFF): written into a digest they made it unreadable, and an
    /// unreadable keystore file is a title gone from the list.
    public static func xmlSafeText(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x9, 0xA, 0xD: return true
            case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return true
            default: return false
            }
        }))
    }

    /// This bundle with every entry checked and spelled one way: ids as
    /// `urn:uuid:` + lower case, keys as 32 lower-case hex digits, key types
    /// as one of `keyTypes`, free text without characters XML cannot hold.
    /// Throws `DigestError.invalidEntry` for the first entry that is none of
    /// those, `DigestError.noKeys` for a bundle without keys.
    public func validated() throws -> DCPKeyBundle {
        guard !keys.isEmpty else { throw DigestError.noKeys }
        var out = self
        out.packageName = Self.safePackageName(packageName)
        out.contentTitle = Self.xmlSafeText(contentTitle)
        out.createdISO8601 = Self.xmlSafeText(createdISO8601)
        var valueByKeyID: [UUID: String] = [:]
        for (index, key) in keys.enumerated() {
            func refuse(_ problem: EntryProblem) -> DigestError {
                .invalidEntry(index: index + 1, problem: problem)
            }
            let type = key.keyType.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.keyTypes.contains(type) else {
                throw refuse(.unknownKeyType(String(Self.xmlSafeText(type).prefix(16))))
            }
            guard let keyID = Self.canonicalUUID(key.keyID) else { throw refuse(.notAUUID(field: "KeyId")) }
            guard let cplID = Self.canonicalUUID(key.cplID) else { throw refuse(.notAUUID(field: "CPL id")) }
            guard let assetID = Self.canonicalUUID(key.assetID) else { throw refuse(.notAUUID(field: "asset id")) }
            var reelID: UUID?
            if let text = key.reelID, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let id = Self.canonicalUUID(text) else { throw refuse(.notAUUID(field: "reel id")) }
                reelID = id
            }
            let hex = key.keyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard hex.count == 32, hex.unicodeScalars.allSatisfy(Self.hexDigits.contains)
            else { throw refuse(.notAnAESKey) }
            if let seen = valueByKeyID[keyID], seen != hex { throw refuse(.twoValues(keyID: keyID)) }
            valueByKeyID[keyID] = hex
            out.keys[index] = Key(keyType: type, keyID: keyID, keyHex: hex,
                                  cplID: cplID, assetID: assetID, reelID: reelID,
                                  annotationText: key.annotationText.map(Self.xmlSafeText),
                                  cplName: key.cplName.map(Self.xmlSafeText))
        }
        return out
    }

    // MARK: Persistence

    /// Overridable store location, so tests never touch the real keystore.
    static var keystoreDirectoryOverride: URL?

    /// Keystore under Application Support, indexed by package name; the
    /// durable copy that survives even if the exported folder is moved.
    ///
    /// Owner-only (0700, files 0600): it holds every content key this Mac
    /// ever made or was given. A keystore written before that rule is
    /// repaired the first time it is used in a run.
    public static var keystoreDirectory: URL {
        let directory = keystoreDirectoryOverride
            ?? AppPaths.applicationSupportDirectory.appendingPathComponent("DCPKeys", isDirectory: true)
        PrivateFiles.repairOnce(directory)
        return directory
    }

    /// Filename convention: <package>.keys.json. Retained because the keystore
    /// is full of them and they must keep loading; new bundles are written as
    /// `.dcpdig` — see `digestFilename(for:)`.
    public static func filename(for packageName: String) -> String {
        safePackageName(packageName) + ".keys.json"
    }

    /// Filename convention for the digest we now write: <package>.dcpdig.
    public static func digestFilename(for packageName: String) -> String {
        safePackageName(packageName) + ".dcpdig"
    }

    /// A package name as a file name: its last path component, without
    /// control characters, never empty, "." or "..".
    ///
    /// The name can come from a file — `packageName` in a `.keys.json`, the
    /// title in a KDM — and becomes a path under the keystore; "../../x" used
    /// to put the key file wherever it said (security review 2026-12-01, L4).
    /// A real package folder name passes through unchanged, so the sibling
    /// `<package>.dcpdig` is still found where it always was.
    public static func safePackageName(_ name: String) -> String {
        let printable = String(String.UnicodeScalarView(
            name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        let last = (printable as NSString).lastPathComponent
        return ExportResult.isSafeFilename(last) ? last : "Untitled"
    }

    /// What tells this title's keys apart from another title of the same
    /// name: the CPL id when the bundle covers one composition, else a short
    /// digest of its key ids.
    var identityTag: String {
        let cpls = Set(keys.map { Self.normalizeUUID($0.cplID) })
        if cpls.count == 1, let only = cpls.first, UUID(uuidString: only) != nil { return only }
        let ids = keys.map { Self.normalizeUUID($0.keyID) }.sorted().joined(separator: ",")
        return SHA256.hash(data: Data(ids.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The keystore's file name for this bundle: `<package>_<CPL id>.dcpdig`.
    ///
    /// Indexed by package name alone, a key file received for one title
    /// replaced the keystore copy of any other title that happened to share
    /// its name — and that copy may be the last one of a master's keys
    /// (security review 2026-12-01, DCP-M3).
    public var keystoreFilename: String {
        "\(Self.safePackageName(packageName))_\(identityTag).dcpdig"
    }

    /// The package name behind a file name this bundle was stored under: a
    /// digest records no package name, so `<package>_<CPL id>.dcpdig` (and
    /// `…-2.dcpdig`, and a copy moved aside beside a package) reads back as
    /// `<package>`, as `<package>.dcpdig` always did. A stem that does not end
    /// in one of this bundle's own ids is returned unchanged.
    static func packageName(fromStoredStem stem: String, of bundle: DCPKeyBundle) -> String {
        let tags = Set([bundle.identityTag] + bundle.keys.map { normalizeUUID($0.cplID) })
        for tag in tags {
            guard let range = stem.range(of: "_" + tag, options: [.backwards, .caseInsensitive]) else { continue }
            let rest = stem[range.upperBound...]
            let counter = rest.first == "-" && rest.count > 1 && rest.dropFirst().allSatisfy(\.isNumber)
            let name = String(stem[..<range.lowerBound])
            if (rest.isEmpty || counter), !name.isEmpty { return name }
        }
        return stem
    }

    /// Every keystore file that may hold `packageName`'s keys, in any of the
    /// names the keystore has used.
    public static func storedFiles(forPackage packageName: String) -> [URL] {
        let safe = safePackageName(packageName)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: keystoreDirectory.path)) ?? []
        return names.filter {
            $0 == digestFilename(for: safe) || $0 == filename(for: safe)
                || ($0.hasPrefix(safe + "_") && $0.hasSuffix(".dcpdig"))
        }.sorted().map { keystoreDirectory.appendingPathComponent($0) }
    }

    // MARK: Never replacing another title's keys

    /// Keys by canonical key id: a trailing space, an upper-case digit or a
    /// `URN:UUID:` prefix no longer makes the same key id a different one.
    private var keyTable: [String: String] {
        var table: [String: String] = [:]
        for key in keys {
            table[Self.normalizeUUID(key.keyID)] = key.keyHex
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return table
    }

    /// Whether every key in `other` is in this bundle, with the same value.
    func covers(_ other: DCPKeyBundle) -> Bool {
        let mine = keyTable
        return other.keyTable.allSatisfy { mine[$0.key] == $0.value }
    }

    /// The key ids this bundle and `other` give different values.
    public func conflictingKeyIDs(with other: DCPKeyBundle) -> Set<UUID> {
        let mine = keyTable
        return Set(other.keyTable.compactMap { id, hex in
            mine[id].flatMap { $0 != hex ? UUID(uuidString: id) : nil }
        })
    }

    /// The key ids the keystore holds under more than one value — a title
    /// whose keys a foreign key file contradicts. `DCPContentKeyResolver`
    /// settles these against the essence when the package is at hand; a UI
    /// listing the keystore can flag them.
    public static func keystoreConflicts() -> Set<UUID> {
        DCPContentKeyResolver.conflictingKeyIDs(in: allStored())
    }

    /// The key ids this bundle gives a value some keystore file disagrees
    /// with. Worth asking before `saveToKeystore()`, to tell the operator
    /// that the file they just loaded contradicts keys already on this Mac.
    public func conflictsWithKeystore() -> Set<UUID> {
        Self.allStored().reduce(into: Set<UUID>()) { $0.formUnion(conflictingKeyIDs(with: $1)) }
    }

    /// One key file put on disk by `writeKeepingOthers`.
    struct PlacedFile {
        var url: URL
        /// What this call wrote at `url`, to know it again; nil when a
        /// byte-identical file was already there and was left as it was.
        var created: KeyFileUndo.CreatedFile?
        /// The file previously at `url`, moved aside for this one.
        var movedAside: KeyFileUndo.MovedFile?
    }

    /// Writes `data` as `directory/name`. A file already there is never
    /// overwritten: one byte-identical to `data` is left as it is (and read
    /// back), anything else — another title's keys, an older copy of these,
    /// an unreadable file — is moved aside under a name of its own first. So
    /// the conventional `<package>.dcpdig` beside a package is this package's,
    /// and every write can be undone without losing what was there.
    ///
    /// The write is durable and read back (`writeVerified`). If it fails, a
    /// file moved aside is moved back — onto a free path only; when that is
    /// not possible the error says where the file now is.
    func writeKeepingOthers(_ data: Data, named name: String, in directory: URL) throws -> PlacedFile {
        let url = directory.appendingPathComponent(name)
        let fm = FileManager.default
        var movedAside: KeyFileUndo.MovedFile?
        if fm.fileExists(atPath: url.path) {
            if (try? Data(contentsOf: url)) == data {
                guard let back = try? Self.loadAny(from: url), back.covers(self) else {
                    throw KeyFileError.notVerified(url)
                }
                return PlacedFile(url: url, created: nil, movedAside: nil)
            }
            let existing = try? Self.loadAny(from: url)
            let stem = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            let tag = existing?.identityTag ?? "previous"
            var aside = directory.appendingPathComponent("\(stem)_\(tag).\(ext)")
            var n = 1
            while fm.fileExists(atPath: aside.path) {
                n += 1
                aside = directory.appendingPathComponent("\(stem)_\(tag)-\(n).\(ext)")
            }
            try fm.moveItem(at: url, to: aside)
            movedAside = .init(original: url, aside: aside, fileNumber: KeyFileUndo.fileNumber(aside))
        }
        do {
            try writeVerified(data, to: url, created: true)
        } catch {
            if let movedAside, !movedAside.restore() {
                throw KeyFileError.notWritten(url, reason: error.localizedDescription,
                                              previousNowAt: movedAside.aside)
            }
            throw error
        }
        return PlacedFile(url: url, created: .init(url: url, data: data), movedAside: movedAside)
    }

    /// Writes `data` to `url` durably (flushed, `close` checked) and reads it
    /// back: only a file that gives every key of this bundle back, with the
    /// same value, counts as written. A file this call created and could not
    /// verify is removed.
    func writeVerified(_ data: Data, to url: URL, created: Bool) throws {
        try PrivateFiles.write(data, to: url, durable: true)
        let back = try? Self.loadAny(from: url)
        guard let back, back.covers(self) else {
            if created { try? FileManager.default.removeItem(at: url) }
            throw KeyFileError.notVerified(url)
        }
    }

    /// Stores this bundle in the keystore under `keystoreFilename`, never
    /// touching a file already there: one that already holds every key of
    /// this bundle, with the same values, makes the store a no-op; anything
    /// else — a file that lacks some of these keys, disagrees about one, or
    /// cannot be read — is left exactly as it is and this bundle takes the
    /// next free name.
    ///
    /// Files are no longer merged. A key file that agreed with a stored one
    /// on every shared key was merged into it, so anyone could add keys to a
    /// genuine title's file and replace its title, InterOp flag and reel ids
    /// (review of M-1) — and every KDM issued from it then carried the extra
    /// keys.
    private func storeInKeystore() throws -> URL {
        let bundle = try validated()
        return try bundle.storeValidatedInKeystore()
    }

    private func storeValidatedInKeystore() throws -> URL {
        let directory = Self.keystoreDirectory
        try PrivateFiles.ensureDirectory(directory)
        let stem = (keystoreFilename as NSString).deletingPathExtension
        var n = 1
        while true {
            let name = n == 1 ? keystoreFilename : "\(stem)-\(n).dcpdig"
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else {
                try writeVerified(Data(dcpDigXML().utf8), to: url, created: true)
                return url
            }
            if let existing = try? Self.loadAny(from: url), existing.covers(self) {
                return url
            }
            n += 1
        }
    }

    // MARK: - Writing the digest
    //
    // The key file is XML rather than our own JSON, in the shape the industry
    // already passes around: Composition → Reel → asset, each asset carrying
    // its KeyId and its AES key.
    //
    // It is written in OUR namespace, under our own root element, and specified
    // at the URI below — a documented, open format we control. The obvious
    // alternative was to emit Fraunhofer's namespace so easyDCP would open the
    // file directly; that was considered and rejected. Their URI resolves to
    // nothing, the format has no published specification, and building our key
    // failsafe on an undocumented identifier belonging to someone else is a
    // dependency with no way to check our work against.
    //
    // The cost is real and should not be discovered later: a reader that
    // matches on Fraunhofer's namespace will NOT open this file. The structure
    // is deliberately identical, so adding support is a namespace string, but
    // nobody else has done it yet.
    //
    // Reading stays permissive in both directions — `fromDCPDig` matches on
    // local names, so it opens Fraunhofer digests, ours, and anything else that
    // adopts the shape. Strict about what we write, liberal about what we read.

    /// The namespace this app's key digests are written in. Versioned in the
    /// URI so a future revision can change the schema without ambiguity.
    public static let digestNamespace = "https://alpha-sub.com/ns/dcp-digest/1"

    /// Text for an element body or an attribute value: the five markup
    /// characters escaped, characters XML cannot carry dropped. EVERY value
    /// written into a digest goes through this, ids and keys included — a
    /// bundle built in code is not validated until it is written.
    static func xmlEscaped(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for ch in xmlSafeText(s) {
            switch ch {
            case "&":  out += "&amp;"
            case "<":  out += "&lt;"
            case ">":  out += "&gt;"
            case "\"": out += "&quot;"
            case "'":  out += "&apos;"
            default:   out.append(ch)
            }
        }
        return out
    }

    /// A stable reel id for a bundle that recorded none.
    ///
    /// Derived from the CPL id and the reel's position rather than generated,
    /// so writing the same bundle twice produces the same document — a digest
    /// you cannot diff is a digest you cannot check.
    private static func syntheticReelID(cplID: String, index: Int) -> String {
        let seed = Data("\(cplID)|reel|\(index)".utf8)
        var bytes = Array(SHA256.hash(data: seed).prefix(16))
        // Stamp version 5 / RFC 4122 variant so it is a well-formed UUID
        // rather than sixteen bytes wearing a UUID's punctuation.
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let uuid = [hex.prefix(8),
                    hex.dropFirst(8).prefix(4),
                    hex.dropFirst(12).prefix(4),
                    hex.dropFirst(16).prefix(4),
                    hex.dropFirst(20).prefix(12)].joined(separator: "-")
        return "urn:uuid:\(uuid)"
    }

    private static func urn(_ s: String) -> String {
        "urn:uuid:\(normalizeUUID(s))"
    }

    /// This bundle as a DCP digest document.
    ///
    /// Grouping is Composition → Reel → asset, which our flat key list only
    /// carries when the keys were recorded with their reel. A bundle that has
    /// no reel ids — anything written before `reelID` existed, or parsed from a
    /// digest that omitted them — still produces a valid document: its assets
    /// go into one synthetic reel per CPL. The keys are what matter, and a
    /// digest that says "these four keys belong to this CPL" unlocks the
    /// package exactly as well as one that also says which reel they sat on.
    /// Which dialect of the digest to emit.
    ///
    /// The two differ in exactly three lines — root element, namespace, and the
    /// version number — because the rest was deliberately built to the same
    /// shape. Everything below the root is unprefixed, so the child elements
    /// are byte-identical either way.
    public enum DigestFlavour: Sendable {
        /// Our own documented format. What every automatic write uses.
        case native
        /// Fraunhofer's namespace, for handing a key file to easyDCP.
        ///
        /// Never written automatically — only by an explicit "export a copy
        /// for easyDCP" action, so the canonical artefact beside a package is
        /// always the one whose specification we publish. A tool reading a
        /// file wants to know what it is; asserting someone else's namespace
        /// is how interoperability works (every LibreOffice-written .docx
        /// asserts Microsoft's), but it should be a thing the operator asked
        /// for, not a thing that happened to them.
        ///
        /// Carries picture, sound and subtitle keys only: Fraunhofer's shape
        /// has no element for auxiliary-data or forensic-marking keys.
        case easyDCPCompatible

        var rootElement: String {
            switch self {
            case .native:            return "DCPKeyDigest"
            case .easyDCPCompatible: return "FHG_DCP_DIGEST"
            }
        }
        var namespace: String {
            switch self {
            case .native:            return DCPKeyBundle.digestNamespace
            case .easyDCPCompatible: return "http://www.fhg.de/2009/04/02/dcpdig"
            }
        }
        /// Every Fraunhofer digest observed in the wild says 2, and how easyDCP
        /// treats a 1 is not something we know. Ours is its own format at its
        /// own version and says 1.
        var version: String {
            switch self {
            case .native:            return "1"
            case .easyDCPCompatible: return "2"
            }
        }
    }

    public func dcpDigXML(flavour: DigestFlavour = .native) -> String {
        // Assets appear in CPL order within a reel; readers key off the element
        // name, but a digest that lists sound before picture reads as careless.
        let order = Dictionary(uniqueKeysWithValues: Self.digestElements.enumerated().map { ($1.keyType, $0) })
        let keys = flavour == .native ? self.keys
            : self.keys.filter { ["MDIK", "MDAK", "MDSK"].contains($0.keyType) }

        var lines: [String] = []
        lines.append("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        lines.append("<\(flavour.rootElement) xmlns=\"\(flavour.namespace)\">")
        lines.append("    <Version>\(flavour.version)</Version>")
        lines.append("    <Conformity>\((isInterop ?? false) ? "INTEROP" : "SMPTE")</Conformity>")
        lines.append("    <InteropMode>\((isInterop ?? false) ? "true" : "false")</InteropMode>")
        lines.append("    <CompositionList>")

        // Stable order: first appearance, so a re-write of the same bundle is
        // byte-identical and a diff of two digests means something.
        var cplOrder: [String] = []
        var byCPL: [String: [Key]] = [:]
        for key in keys {
            let id = Self.urn(key.cplID)
            if byCPL[id] == nil { cplOrder.append(id) }
            byCPL[id, default: []].append(key)
        }

        for cplID in cplOrder {
            let cplKeys = byCPL[cplID] ?? []
            let name = cplKeys.compactMap(\.cplName).first ?? contentTitle
            lines.append("        <Composition>")
            lines.append("            <Id>\(Self.xmlEscaped(cplID))</Id>")
            lines.append("            <AnnotationText>\(Self.xmlEscaped(name))</AnnotationText>")
            lines.append("            <ContentTitleText>\(Self.xmlEscaped(name))</ContentTitleText>")
            lines.append("            <ReelList>")

            // A reel carries AT MOST ONE MainPicture, MainSound and
            // MainSubtitle — that is the shape of the format, and a reader
            // takes the first of each and ignores the rest. So grouping is not
            // just "by reel id": a bucket that already holds a picture cannot
            // take a second one, or the second key is written into a document
            // that no reader will ever give back. (Found by the round-trip
            // test: six keys in, three out.)
            //
            // Keys that carry a reel id land in that reel, which is the normal
            // case. Keys that do not — anything written before reel ids were
            // recorded — are dealt into as many synthetic reels as it takes,
            // one asset of each kind per reel. That is also what the package
            // actually looked like.
            var reelOrder: [String] = []
            var byReel: [String: [Key]] = [:]
            var kindsInReel: [String: Set<String>] = [:]
            var syntheticCount = 0

            for key in cplKeys {
                var id: String
                if let recorded = key.reelID.map(Self.urn),
                   kindsInReel[recorded]?.contains(key.keyType) != true {
                    id = recorded
                } else if let recorded = key.reelID.map(Self.urn) {
                    // Two assets of one kind on the same recorded reel: not
                    // something a real CPL produces, but the keys must survive.
                    syntheticCount += 1
                    id = Self.syntheticReelID(cplID: cplID, index: syntheticCount)
                    _ = recorded
                } else {
                    // Spill into the first synthetic reel with room for it.
                    var index = 0
                    repeat {
                        index += 1
                        id = Self.syntheticReelID(cplID: cplID, index: index)
                    } while kindsInReel[id]?.contains(key.keyType) == true
                    syntheticCount = max(syntheticCount, index)
                }
                if byReel[id] == nil { reelOrder.append(id) }
                byReel[id, default: []].append(key)
                kindsInReel[id, default: []].insert(key.keyType)
            }

            for reelID in reelOrder {
                lines.append("                <Reel>")
                lines.append("                    <Id>\(Self.xmlEscaped(reelID))</Id>")
                let assets = (byReel[reelID] ?? []).sorted {
                    (order[$0.keyType] ?? 9) < (order[$1.keyType] ?? 9)
                }
                for asset in assets {
                    let element = Self.digestElement(forKeyType: asset.keyType)
                    lines.append("                    <\(element)>")
                    lines.append("                        <Id>\(Self.xmlEscaped(Self.urn(asset.assetID)))</Id>")
                    if let text = asset.annotationText, !text.isEmpty {
                        lines.append("                        <AnnotationText>\(Self.xmlEscaped(text))</AnnotationText>")
                    }
                    lines.append("                        <KeyId>\(Self.xmlEscaped(Self.urn(asset.keyID)))</KeyId>")
                    lines.append("                        <Key>\(Self.xmlEscaped(asset.keyHex.lowercased()))</Key>")
                    lines.append("                    </\(element)>")
                }
                lines.append("                </Reel>")
            }
            lines.append("            </ReelList>")
            lines.append("        </Composition>")
        }
        lines.append("    </CompositionList>")
        lines.append("</\(flavour.rootElement)>")
        // Trailing newline for the same reason the CPL and PKL get one.
        return lines.joined(separator: "\n") + "\n"
    }

    /// Where an encrypted export leaves its key file.
    ///
    /// Beside the package is the default and what every version so far did.
    /// A vault folder exists because a key file beside the DCP travels with the
    /// DCP — onto the drive that goes to the lab — and some houses keep keys
    /// somewhere the delivery copy cannot reach. Both is the belt-and-braces
    /// case, and it is common enough to be a setting rather than a habit.
    public struct DigestDestinations: Sendable, Equatable {
        /// Write `<package>.dcpdig` next to the package folder.
        public var besidePackage: Bool
        /// Also write it into this folder, when set.
        public var folder: URL?
        /// Write a second copy in Fraunhofer's namespace, for easyDCP, beside
        /// each of the above as `<package>-easyDCP.dcpdig`.
        public var alsoEasyDCPCompatible: Bool

        public init(besidePackage: Bool = true,
                    folder: URL? = nil,
                    alsoEasyDCPCompatible: Bool = false) {
            self.besidePackage = besidePackage
            self.folder = folder
            self.alsoEasyDCPCompatible = alsoEasyDCPCompatible
        }

        public static let `default` = DigestDestinations()
    }

    /// Filename of the easyDCP-flavoured copy, which must not collide with the
    /// native one — two files asserting different namespaces under one name is
    /// how the wrong one gets handed to a lab.
    public static func easyDCPDigestFilename(for packageName: String) -> String {
        safePackageName(packageName) + "-easyDCP.dcpdig"
    }

    /// One place a copy of the key file goes.
    public enum KeyFileDestination: Sendable, Equatable {
        /// `<package>.dcpdig` next to the package folder.
        case besidePackage
        /// The operator's key folder (`DigestDestinations.folder`).
        case folder(URL)
        /// This Mac's content key store (`keystoreDirectory`).
        case keystore

        /// Where, as a phrase for a message to the operator ("could not be
        /// saved <displayName>"). Never holds key material.
        public var displayName: String {
            switch self {
            case .besidePackage:
                return String(localized: "beside the package")
            case .folder(let url):
                let path = url.path
                return String(localized: "in the key folder “\(path)”")
            case .keystore:
                return String(localized: "in this Mac's content key store")
            }
        }
    }

    /// What `secure(besides:destinations:)` did: a description, read-only.
    /// It cannot undo anything — the export that secured the keys keeps that
    /// (`KeyFileUndo`) and spends it when it fails or finishes.
    public struct KeyFileReport: Sendable {
        public struct Failure: Sendable {
            public let destination: KeyFileDestination
            /// The file system's own reason (`localizedDescription`), which
            /// names files and folders, never key material.
            public let reason: String
        }
        /// Every file written and read back, in destination order.
        public internal(set) var written: [URL] = []
        /// The destinations that could not be written, each with its reason.
        public internal(set) var failures: [Failure] = []
        /// Which destinations hold the keys.
        public internal(set) var savedTo: [KeyFileDestination] = []

        init() {}
    }

    /// The undo of one `secure` call, for the export that made it: removes
    /// the key files it wrote beside the package and in the key folder and
    /// puts back what it moved aside. Not public: a finished export's report
    /// carries no way to take its keys away.
    ///
    /// The keystore entry is never undone. The store never ships, is private
    /// to this Mac, and is append-only by design (nothing in it is ever
    /// deleted automatically); a leftover entry for a package that was not
    /// finished costs nothing, a deleted one that was needed costs the
    /// package.
    package struct KeyFileUndo: Sendable {
        /// A file that was at a destination and moved aside for this one.
        struct MovedFile: Sendable {
            var original: URL
            var aside: URL
            /// The file's identity on its volume, kept across the rename: the
            /// one moved back must be the one moved away.
            var fileNumber: UInt64?

            /// Moves the file back, onto a free path only. True when done.
            func restore() -> Bool {
                let fm = FileManager.default
                guard !fm.fileExists(atPath: original.path),
                      fileNumber != nil, KeyFileUndo.fileNumber(aside) == fileNumber
                else { return false }
                return (try? fm.moveItem(at: aside, to: original)) != nil
            }
        }

        /// A file this export wrote, and how to know it again: the digest
        /// of the exact bytes written and its file number. The key table is
        /// not enough — two exports that only carry inherited keys (an
        /// encrypted VF generating none) hold the same keys under different
        /// CPLs, and each file is its own export's.
        struct CreatedFile: Sendable {
            var url: URL
            var digest: SHA256.Digest
            var fileNumber: UInt64?

            init(url: URL, data: Data) {
                self.url = url
                digest = SHA256.hash(data: data)
                fileNumber = KeyFileUndo.fileNumber(url)
            }

            /// Whether `candidate` is this file — at its own path, or renamed
            /// aside by another export: same file number, same bytes.
            func isAt(_ candidate: URL) -> Bool {
                guard let fileNumber, KeyFileUndo.fileNumber(candidate) == fileNumber,
                      let bytes = try? Data(contentsOf: candidate) else { return false }
                return SHA256.hash(data: bytes) == digest
            }
        }

        var created: [CreatedFile] = []
        var movedAside: [MovedFile] = []

        init() {}

        static func fileNumber(_ url: URL) -> UInt64? {
            ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber]
                as? NSNumber)?.uint64Value
        }

        /// Undoes the key files, removing only a file this export wrote —
        /// the same file (number) with the same bytes it wrote — never a file
        /// another export put at the same path, even one holding the same
        /// keys. When another export moved this one's file aside, it is found
        /// under its new name and removed there. Returns what could not be
        /// undone, as paths; none of it is key material.
        package func rollBack() -> [KeyFileLeftover] {
            let fm = FileManager.default
            var leftovers: [KeyFileLeftover] = []
            func remove(_ url: URL) {
                do { try fm.removeItem(at: url) } catch {
                    leftovers.append(.init(url: url, kind: .notRemoved))
                }
            }
            for file in created {
                let url = file.url
                if file.isAt(url) {
                    remove(url)
                    continue
                }
                // Not ours any more: another export moved this file aside
                // (`<stem>_<tag>.<ext>`) and wrote its own. Ours is removed
                // where it went; theirs is left alone.
                let directory = url.deletingLastPathComponent()
                let name = url.lastPathComponent
                let stem = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension
                let moved = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
                    .filter { $0.hasPrefix(stem + "_") && ($0 as NSString).pathExtension == ext }
                    .map { directory.appendingPathComponent($0) }
                    .first(where: file.isAt)
                if let moved {
                    remove(moved)
                } else if fm.fileExists(atPath: url.path) {
                    leftovers.append(.init(url: url, kind: .replaced))
                }
            }
            for moved in movedAside where fm.fileExists(atPath: moved.aside.path) {
                if !moved.restore() {
                    leftovers.append(.init(url: moved.aside, kind: .notRestored(original: moved.original)))
                }
            }
            return leftovers
        }
    }

    /// Something a key-file rollback could not undo. Paths only.
    public struct KeyFileLeftover: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// This export's key file is still at `url`: removing it failed.
            case notRemoved
            /// `url` no longer holds this export's key file and was left
            /// alone; the file it held was not found.
            case replaced
            /// A file this export moved aside is still at `url`: `original`
            /// is taken, or the file there is not the one moved.
            case notRestored(original: URL)
        }
        public let url: URL
        public let kind: Kind

        var sentence: String {
            let path = url.path
            switch kind {
            case .notRemoved:
                return String(localized: "“\(path)” still holds this export's content keys")
            case .replaced:
                return String(localized: "“\(path)” now holds another key file and was left alone")
            case .notRestored(let original):
                let originalPath = original.path
                return String(localized: "“\(path)” was moved aside and could not go back to “\(originalPath)”")
            }
        }
    }

    /// What was left on disk when the keys could be saved nowhere.
    public enum LeftOnDisk: Sendable, Equatable {
        /// Nothing: no key file, and no package (the check before an export).
        case nothing
        /// No key file. Says nothing about anything else the caller wrote.
        case noKeyFile
        /// A package folder with no CPL, PKL or ASSETMAP: empty, or holding
        /// encrypted essence that can never be unlocked.
        case unfinishedPackage(URL)
    }

    /// Securing content keys failed. No case carries key material, in its
    /// text or its associated values.
    public enum KeyFileError: LocalizedError {
        /// No destination could take the keys.
        case notSaved(reasons: [String], left: LeftOnDisk)
        /// `write(besides:)`: some destinations took the keys, others did not.
        case partlySaved(written: [URL], reasons: [String])
        /// The file was written but reading it back did not give every key.
        case notVerified(URL)
        /// The file could not be written, and the one that was at its path,
        /// moved aside first, could not go back.
        case notWritten(URL, reason: String, previousNowAt: URL)
        /// An export failed after securing its keys (`underlying`), and
        /// undoing its key files left these behind.
        case undoIncomplete(underlying: any Error, leftovers: [KeyFileLeftover])

        public var errorDescription: String? {
            switch self {
            case .notSaved(let reasons, let left):
                let why = reasons.joined(separator: "; ")
                switch left {
                case .nothing:
                    return String(localized: "The content keys could not be saved in any of the chosen key destinations (\(why)). Nothing was written: make a key destination writable, or choose another, and export again.")
                case .noKeyFile:
                    return String(localized: "The content keys could not be saved in any of the chosen key destinations (\(why)). No key file was written.")
                case .unfinishedPackage(let url):
                    let path = url.path
                    return String(localized: "The content keys could not be saved in any of the chosen key destinations (\(why)). The export stopped before writing the CPL, PKL and ASSETMAP. The package folder “\(path)” was left with what had been written so far, which can never be unlocked: delete it, make a key destination writable, and export again.")
                }
            case .partlySaved(let written, let reasons):
                let files = written.map(\.lastPathComponent).joined(separator: ", ")
                let why = reasons.joined(separator: "; ")
                return String(localized: "The content keys were saved to \(files), but not everywhere that was chosen (\(why)).")
            case .notVerified(let url):
                let name = url.lastPathComponent
                return String(localized: "“\(name)” was written, but reading it back did not give every content key.")
            case .notWritten(let url, let reason, let aside):
                let name = url.lastPathComponent
                let asidePath = aside.path
                return String(localized: "“\(name)” could not be written (\(reason)). The key file that was there is now “\(asidePath)”.")
            case .undoIncomplete(let underlying, let leftovers):
                let cause = underlying is CancellationError
                    ? String(localized: "The export was cancelled")
                    : underlying.localizedDescription
                let left = leftovers.map(\.sentence).joined(separator: "; ")
                return String(localized: "\(cause). Undoing its content-key files was incomplete: \(left).")
            }
        }
    }

    /// Writes the bundle to the chosen destinations AND into the keystore, as a
    /// `.dcpdig` digest — the format easyDCP and the rest of the industry
    /// already read, so an encrypted package we wrote can be opened elsewhere
    /// without a conversion step.
    ///
    /// The files written. Throws when the bundle is invalid (nothing is
    /// written), and whenever a destination failed: `KeyFileError.notSaved`
    /// when none took the keys, `.partlySaved` (naming the files that were
    /// written) when some did. Every destination is tried before it throws.
    /// An export should call `secure(besides:destinations:)`, which returns
    /// the partial outcome instead of throwing it.
    @discardableResult
    public func write(besides packageURL: URL,
                      destinations: DigestDestinations = .default) throws -> [URL] {
        let report = try secure(besides: packageURL, destinations: destinations)
        guard report.failures.isEmpty else {
            throw KeyFileError.partlySaved(
                written: report.written,
                reasons: report.failures.map { "\($0.destination.displayName): \($0.reason)" })
        }
        return report.written
    }

    /// Puts the keys in every chosen destination before an encrypted export
    /// is called done.
    ///
    /// Every destination is tried on its own — beside the package (when
    /// chosen), the key folder (when set) and the keystore (always) — so one
    /// that fails never skips the others. Each copy is flushed to the device
    /// and read back before it counts. A destination that was not chosen is
    /// never written: "beside the package" off means no key file beside the
    /// package, whatever else fails. When no destination took the keys this
    /// throws `KeyFileError.notSaved(reasons:left: .noKeyFile)`.
    ///
    /// Before this, the destinations were written in sequence and the first
    /// failure skipped the rest: with "beside the package" off and the key
    /// folder unreachable, the keystore copy was never attempted.
    ///
    /// Throws without writing anything when the bundle is invalid.
    @discardableResult
    public func secure(besides packageURL: URL,
                       destinations: DigestDestinations = .default) throws -> KeyFileReport {
        try secureUndoably(besides: packageURL, destinations: destinations).report
    }

    /// `secure`, with the undo of what it wrote, for an export that may still
    /// fail after its keys are secured. The undo stays with the caller and is
    /// never handed on.
    package func secureUndoably(besides packageURL: URL,
                                destinations: DigestDestinations = .default) throws
        -> (report: KeyFileReport, undo: KeyFileUndo) {
        let bundle = try validated()
        let data = Data(bundle.dcpDigXML().utf8)
        let easyData = destinations.alsoEasyDCPCompatible
            ? Data(bundle.dcpDigXML(flavour: .easyDCPCompatible).utf8) : nil
        var report = KeyFileReport()
        var undo = KeyFileUndo()

        /// One directory's worth of copies. Sibling, not inside: a key file
        /// must never ship inside the DCP folder. Every copy is 0600 — it
        /// unlocks the package, wherever it sits. The destination holds the
        /// keys once our own copy is written; the easyDCP copy beside it is an
        /// extra, whose failure is reported without undoing the first.
        func writeInto(_ directory: URL, _ destination: KeyFileDestination) throws {
            func place(_ data: Data, _ name: String) throws {
                let placed = try bundle.writeKeepingOthers(data, named: name, in: directory)
                report.written.append(placed.url)
                if let created = placed.created { undo.created.append(created) }
                if let aside = placed.movedAside { undo.movedAside.append(aside) }
            }
            try place(data, Self.digestFilename(for: packageName))
            if let easyData {
                do { try place(easyData, Self.easyDCPDigestFilename(for: packageName)) } catch {
                    report.failures.append(.init(destination: destination,
                                                 reason: error.localizedDescription))
                }
            }
        }
        func attempt(_ destination: KeyFileDestination, _ body: () throws -> Void) {
            do {
                try body()
                report.savedTo.append(destination)
            } catch {
                report.failures.append(.init(destination: destination,
                                             reason: error.localizedDescription))
            }
        }

        // 1. Beside the package.
        if destinations.besidePackage {
            attempt(.besidePackage) { try writeInto(packageURL.deletingLastPathComponent(), .besidePackage) }
        }

        // 2. The operator's vault folder.
        if let folder = destinations.folder {
            attempt(.folder(folder)) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try writeInto(folder, .folder(folder))
            }
        }

        // 3. Durable keystore copy — ALWAYS, whatever the destinations say.
        //    It is the failsafe that makes a lost key file survivable, and an
        //    operator who unticks "beside the package" is choosing where the
        //    delivery copy goes, not asking to be left with none.
        attempt(.keystore) { report.written.append(try bundle.storeValidatedInKeystore()) }

        guard !report.savedTo.isEmpty else {
            throw KeyFileError.notSaved(
                reasons: report.failures.map { "\($0.destination.displayName): \($0.reason)" },
                left: .noKeyFile)
        }
        return (report, undo)
    }

    /// Checks, before an encrypted export writes anything, that at least one
    /// of the destinations `secure(besides:destinations:)` would use can take
    /// a key file: in each, a small file is written the same way (durably,
    /// 0600) and read back, then removed. Throws `KeyFileError.notSaved(…,
    /// left: .nothing)` when none can, so hours of encoding are not spent on a
    /// package whose keys would have nowhere to go. Returns the destinations
    /// that failed, when others passed.
    ///
    /// A key folder that does not exist yet is created, as the export would.
    @discardableResult
    public static func checkDestinations(besides packageURL: URL,
                                         destinations: DigestDestinations = .default) throws
        -> [KeyFileReport.Failure] {
        var failures: [KeyFileReport.Failure] = []
        var passed = 0
        func probe(_ destination: KeyFileDestination, _ directory: () throws -> URL) {
            do {
                let dir = try directory()
                let url = dir.appendingPathComponent(".alphashared-keycheck-\(UUID().uuidString)")
                let payload = Data(UUID().uuidString.utf8)
                try PrivateFiles.write(payload, to: url, durable: true)
                defer { try? FileManager.default.removeItem(at: url) }
                guard (try? Data(contentsOf: url)) == payload else {
                    throw KeyFileError.notVerified(url)
                }
                passed += 1
            } catch {
                failures.append(.init(destination: destination, reason: error.localizedDescription))
            }
        }
        if destinations.besidePackage {
            probe(.besidePackage) { packageURL.deletingLastPathComponent() }
        }
        if let folder = destinations.folder {
            probe(.folder(folder)) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                return folder
            }
        }
        probe(.keystore) {
            let dir = keystoreDirectory
            try PrivateFiles.ensureDirectory(dir)
            return dir
        }
        guard passed > 0 else {
            throw KeyFileError.notSaved(
                reasons: failures.map { "\($0.destination.displayName): \($0.reason)" },
                left: .nothing)
        }
        return failures
    }

    /// Whether `hex` is an AES-128 content key as a key file holds it: 32
    /// hexadecimal digits (surrounding white space and case aside).
    public static func isAESKeyHex(_ hex: String) -> Bool {
        let h = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return h.count == 32 && h.unicodeScalars.allSatisfy(hexDigits.contains)
    }

    public static func load(from url: URL) throws -> DCPKeyBundle {
        try JSONDecoder().decode(DCPKeyBundle.self, from: Data(contentsOf: url)).validated()
    }

    /// Writes the bundle to the keystore only (no sibling copy) — used when
    /// keys are loaded manually at import time, so later opens of the same
    /// package resolve automatically.
    @discardableResult
    ///
    /// Under `keystoreFilename`, merged with or beside what is already there,
    /// never over another title's keys — see `storeInKeystore()`.
    public func saveToKeystore() throws -> URL {
        try storeInKeystore()
    }

    // MARK: - Content-key resolution (for decrypting essence at playback)

    /// A key id as one string, whatever its spelling — the UUID in lower
    /// case without `urn:uuid:`. Text that is not a UUID comes back trimmed
    /// and lower-cased, so it can never equal a real one.
    static func normalizeUUID(_ s: String) -> String {
        if let uuid = canonicalUUID(s) { return uuid.uuidString.lowercased() }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func hexToData(_ hex: String) -> Data? {
        let s = hex.hasPrefix("0x") ? String(hex.dropFirst(2)) : hex
        guard s.count % 2 == 0 else { return nil }
        var d = Data(capacity: s.count / 2)
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2)
            guard let b = UInt8(s[i..<j], radix: 16) else { return nil }
            d.append(b); i = j
        }
        return d
    }

    /// The 16-byte AES content key whose KeyId matches `keyID` (accepts a bare
    /// or `urn:uuid:`-prefixed uuid, case-insensitive). This is what the CPL
    /// references on an encrypted asset.
    ///
    /// One bundle's answer. Several bundles may disagree about a key id —
    /// resolve through `DCPContentKeyResolver`, never by taking the first
    /// bundle that answers.
    public func aesKey(forKeyID keyID: String) -> Data? {
        let target = Self.normalizeUUID(keyID)
        return keys.first { Self.normalizeUUID($0.keyID) == target }
            .flatMap { Self.hexToData($0.keyHex) }
    }

    /// The 16-byte AES content key for the asset with `assetID` and the given
    /// key type ("MDIK" picture, "MDAK" sound, "MDSK" subtitle).
    public func aesKey(forAssetID assetID: String, keyType: String) -> Data? {
        let target = Self.normalizeUUID(assetID)
        return keys.first { Self.normalizeUUID($0.assetID) == target && $0.keyType == keyType }
            .flatMap { Self.hexToData($0.keyHex) }
    }

    /// The first key of a given type (MDIK/MDAK/MDSK) — DCPs have one picture and
    /// one sound key, so this resolves the picture/sound key without a keyID.
    public func firstAESKey(keyType: String) -> Data? {
        keys.first { $0.keyType == keyType }.flatMap { Self.hexToData($0.keyHex) }
    }

    /// All bundles in the keystore (for a "manage keys / issue KDM" list).
    ///
    /// Both spellings: new bundles are written as `.dcpdig`, and every keystore
    /// that predates that change is full of `.keys.json`. Dropping the old ones
    /// would lock packages that this machine encrypted itself — `loadAny` picks
    /// the parser by content, so neither needs special handling here.
    public static func allStored() -> [DCPKeyBundle] {
        guard let names = try? FileManager.default.contentsOfDirectory(
            atPath: keystoreDirectory.path) else { return [] }
        return names
            .filter { $0.hasSuffix(".keys.json") || $0.hasSuffix(".dcpdig") }
            .compactMap { try? loadAny(from: keystoreDirectory.appendingPathComponent($0)) }
    }

    // MARK: - Listing the keystore, refused files included

    /// One file in the keystore, as a list of the store shows it.
    public struct StoredFile: Sendable, Identifiable {
        public var id: URL { url }
        public let url: URL
        /// The file's keys — nil when the file was refused, and then its keys
        /// are never used: `allStored()` and every lookup skip it.
        public let bundle: DCPKeyBundle?
        /// Why the file was refused (already localized), when it was.
        public let refusal: String?
        /// Key ids this file gives a value another stored file contradicts.
        /// Which one is right is settled against the essence when the
        /// package is opened (`DCPContentKeyResolver`).
        public let conflictingKeyIDs: Set<UUID>
        /// For a refused file: how many KeyId/key pairs could still be read
        /// out of it. They are used only where a package's essence confirms
        /// them (`DCPContentKeyResolver.keystoreSources()`).
        public let salvagedKeyCount: Int
        public let modified: Date?

        /// The bundle's package name, or the file's own name for a refused file.
        public var packageName: String {
            if let bundle { return bundle.packageName }
            var name = url.lastPathComponent
            for suffix in [".keys.json", ".dcpdig"] where name.hasSuffix(suffix) {
                name = String(name.dropLast(suffix.count))
            }
            return safePackageName(name)
        }
        public var isRefused: Bool { bundle == nil }
    }

    /// Every key file in the keystore, in name order — the ones `loadAny`
    /// refuses as well, with the reason. A refused file used to vanish from
    /// the list, so an operator could neither see nor delete it; one already
    /// poisoned with two values for a KeyId (security review 2026-12-02,
    /// M-1) still sits there holding the genuine key beside the foreign one.
    public static func keystoreContents() -> [StoredFile] {
        let directory = keystoreDirectory
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".keys.json") || $0.hasSuffix(".dcpdig") }
            .filter { !isDirectory(directory.appendingPathComponent($0)) }
            .sorted()
        let read: [(url: URL, bundle: DCPKeyBundle?, refusal: String?)] = names.map { name in
            let url = directory.appendingPathComponent(name)
            do {
                return (url, try loadAny(from: url), nil)
            } catch let error as DigestError {
                return (url, nil, error.localizedDescription)
            } catch {
                return (url, nil, DigestError.unreadable.localizedDescription)
            }
        }
        let valid = read.compactMap(\.bundle)
        return read.map { entry in
            let conflicts = entry.bundle.map { mine in
                valid.reduce(into: Set<UUID>()) { $0.formUnion(mine.conflictingKeyIDs(with: $1)) }
            } ?? []
            let salvaged = entry.bundle == nil ? salvagedKeys(from: entry.url) : []
            let attributes = try? FileManager.default.attributesOfItem(atPath: entry.url.path)
            return StoredFile(url: entry.url, bundle: entry.bundle, refusal: entry.refusal,
                              conflictingKeyIDs: conflicts,
                              salvagedKeyCount: salvaged.count,
                              modified: attributes?[.modificationDate] as? Date)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        // attributesOfItem does not follow a symbolic link: a link is a file.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    /// The KeyId/key pairs a key file the reader refuses still holds, read
    /// leniently — for a keystore file poisoned before validation existed: a
    /// second value merged in under the genuine KeyId, or markup that broke
    /// the XML around the genuine entry. Never used as keys directly: they
    /// are candidates the essence must confirm.
    public static func salvagedKeys(from url: URL) -> [DCPContentKeyResolver.Candidate] {
        guard let data = try? Data(contentsOf: url), data.count <= 4 * 1024 * 1024 else { return [] }
        var pairs: [(String, String)] = []
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let keys = object["keys"] as? [[String: Any]] {
            pairs = keys.compactMap { key in
                guard let id = key["keyID"] as? String, let hex = key["keyHex"] as? String else { return nil }
                return (id, hex)
            }
        } else {
            let text = String(decoding: data, as: UTF8.self)
            let pattern = #"<(?:[A-Za-z_][\w.-]*:)?KeyId>([^<]{0,80})</(?:[A-Za-z_][\w.-]*:)?KeyId>\s*"#
                + #"(?:<(?:[A-Za-z_][\w.-]*:)?AnnotationText>[^<]*</(?:[A-Za-z_][\w.-]*:)?AnnotationText>\s*)?"#
                + #"<(?:[A-Za-z_][\w.-]*:)?Key>\s*([0-9A-Fa-f]{32})\s*</(?:[A-Za-z_][\w.-]*:)?Key>"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let ns = text as NSString
            pairs = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
                (ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2)))
            }
        }
        var out: [DCPContentKeyResolver.Candidate] = []
        for (id, hex) in pairs {
            let hex = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let kid = canonicalUUID(id), hex.count == 32, let value = hexToData(hex), value.count == 16 else { continue }
            let candidate = DCPContentKeyResolver.Candidate(keyID: kid, value: value)
            if !out.contains(candidate) { out.append(candidate) }
        }
        return out
    }

    public enum RemovalError: LocalizedError {
        case notInKeystore
        public var errorDescription: String? {
            String(localized: "That file is not in this Mac's content key store.")
        }
    }

    /// Deletes one key file from the keystore, read or refused. Anything
    /// that is not a key file directly inside the keystore — a directory
    /// named like one included — is left alone; a symbolic link is removed,
    /// never what it points to.
    public static func removeStoredFile(at url: URL) throws {
        let directory = keystoreDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let name = url.lastPathComponent
        guard parent.path == directory.path,
              name.hasSuffix(".keys.json") || name.hasSuffix(".dcpdig"),
              !isDirectory(directory.appendingPathComponent(name)) else {
            throw RemovalError.notInKeystore
        }
        try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }

    // MARK: - EasyDCP .dcpdig import

    public enum DigestError: LocalizedError {
        case unreadable, noKeys
        /// Entry `index` (1-based) is malformed; the whole file is refused.
        case invalidEntry(index: Int, problem: EntryProblem)
        public var errorDescription: String? {
            switch self {
            case .unreadable:
                return String(localized: "That file isn't a readable DCP digest (.dcpdig / .keys.json).")
            case .noKeys:
                return String(localized: "No content keys were found in that digest.")
            case .invalidEntry(let index, let problem):
                // String(index), not index: an interpolated Int makes the
                // runtime key "%lld", which the catalog extractor cannot see.
                return String(localized: "That key file was refused — entry \(String(index)): \(problem.localizedDescription)")
            }
        }
    }

    /// Loads either our native `.keys.json` OR an EasyDCP/Fraunhofer `.dcpdig`
    /// XML digest, picking the parser by content (works regardless of extension).
    public static func loadAny(from url: URL) throws -> DCPKeyBundle {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8),
           text.contains("DCPKeyDigest") || text.contains("FHG_DCP_DIGEST")
            || text.contains("<dcpdig") || text.contains("dcp-digest") {
            let stem = url.deletingPathExtension().lastPathComponent
            var bundle = try fromDCPDig(data: data, fallbackName: stem)
            bundle.packageName = safePackageName(packageName(fromStoredStem: stem, of: bundle))
            return bundle
        }
        return try JSONDecoder().decode(DCPKeyBundle.self, from: data).validated()
    }

    /// Parses a Fraunhofer/EasyDCP `.dcpdig` (namespace
    /// `http://www.fhg.de/2009/04/02/dcpdig`): CompositionList → Reel →
    /// MainPicture/MainSound/MainSubtitle, each with Id / KeyId / Key. Maps to
    /// our bundle with 430-1 key types (MDIK picture / MDAK sound / MDSK subtitle).
    public static func fromDCPDig(data: Data, fallbackName: String) throws -> DCPKeyBundle {
        guard let doc = try? UntrustedXML.document(data: data) else { throw DigestError.unreadable }

        func text(_ node: XMLNode, _ local: String) -> String? {
            (try? node.nodes(forXPath: ".//*[local-name()='\(local)']"))?.first?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func uuid(_ s: String?) -> UUID? {
            s.flatMap(canonicalUUID)
        }
        // In reel order, so entry numbers in a refusal point at the file.
        let assetKinds = digestElements

        /// A child element's own text, NOT a descendant's.
        ///
        /// `text()` searches with `.//`, which from a Reel node finds the first
        /// matching element anywhere beneath it — so a Reel's own Id read as
        /// its MainPicture's Id, and every asset in the reel would be recorded
        /// against the wrong reel. Fine for the leaf lookups below, wrong here.
        func childText(_ node: XMLNode, _ local: String) -> String? {
            (try? node.nodes(forXPath: "./*[local-name()='\(local)']"))?.first?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var keys: [Key] = []
        var entry = 0
        func refuse(_ problem: EntryProblem) -> DigestError {
            .invalidEntry(index: max(entry, 1), problem: problem)
        }
        var title = fallbackName
        var interop: Bool?
        if let mode = (try? doc.nodes(forXPath: "//*[local-name()='InteropMode']"))?
            .first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) {
            interop = (mode.lowercased() == "true")
        }
        let comps = (try? doc.nodes(forXPath: "//*[local-name()='Composition']")) ?? []
        // An asset without both a KeyId and a Key is skipped, as it always
        // was: a plaintext asset listed for completeness, or one whose key the
        // digest does not hold. One that carries both must carry them well
        // formed, under a composition and reel whose ids are UUIDs — otherwise
        // the file is refused, not trimmed to the entries that happened to
        // parse.
        for comp in comps {
            let cplID = uuid(childText(comp, "Id"))
            let cplName = childText(comp, "ContentTitleText")
                ?? childText(comp, "AnnotationText")
            if let t = cplName, !t.isEmpty { title = t }
            for reel in (try? comp.nodes(forXPath: ".//*[local-name()='Reel']")) ?? [] {
                let reelText = childText(reel, "Id")
                let reelID = uuid(reelText)
                for (tag, type) in assetKinds {
                    guard let asset = (try? reel.nodes(forXPath: ".//*[local-name()='\(tag)']"))?.first
                    else { continue }
                    guard let keyText = text(asset, "KeyId"), let hex = text(asset, "Key") else { continue }
                    entry += 1
                    guard let cplID else { throw refuse(.notAUUID(field: "CPL id")) }
                    if let reelText, !reelText.isEmpty, reelID == nil {
                        throw refuse(.notAUUID(field: "reel id"))
                    }
                    guard let assetID = uuid(text(asset, "Id")) else { throw refuse(.notAUUID(field: "asset id")) }
                    guard let keyID = uuid(keyText) else { throw refuse(.notAUUID(field: "KeyId")) }
                    keys.append(Key(keyType: type, keyID: keyID, keyHex: hex,
                                    cplID: cplID, assetID: assetID,
                                    reelID: reelID,
                                    annotationText: childText(asset, "AnnotationText"),
                                    cplName: cplName))
                }
            }
        }
        guard !keys.isEmpty else { throw DigestError.noKeys }
        return try DCPKeyBundle(packageName: safePackageName(fallbackName), contentTitle: title,
                                createdISO8601: "", keys: keys, isInterop: interop).validated()
    }
}
