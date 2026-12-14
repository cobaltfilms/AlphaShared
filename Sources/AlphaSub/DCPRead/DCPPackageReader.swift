import Foundation
import AlphaSubCore
import AlphaSubDCPNaming
import AlphaSubFormats

// MARK: - DCP package import
//
// Parses a full DCP folder: ASSETMAP → (PKL) → CPL → reels, extracts the
// subtitle asset of every reel (InterOp CineCanvas XML directly, SMPTE
// 429-5 MXF via the KLV unwrap) and returns the composition graph plus one
// merged subtitle Track per language with reel-local times rebased onto the
// composition timeline.

public enum DCPPackageReader {

    public enum ReadError: LocalizedError {
        case noAssetMap
        case noCPL
        case encrypted
        /// Key files disagree about `count` of the package's content keys and
        /// the package's own essence could not settle which value is right
        /// (track file missing or unreadable, or no encrypted frame within
        /// its first `DCPEssenceDecryptor.defaultScanLimit` KLV items).
        /// `files` are the key files involved.
        case conflictingKeys(count: Int, files: [URL])
        /// Every value at hand for `count` content keys was tested against
        /// this package and none opens it. `package` names it (folder, CPL
        /// ids). No key file is blamed: the package is not authenticated — a
        /// crafted one, or one damaged bit in a track file, fails a genuine
        /// key just the same — so nothing is changed and nothing is advised.
        case keysDoNotOpenPackage(count: Int, package: String)
        case badXML(String)

        static func names(_ files: [URL]) -> String {
            files.isEmpty ? "—" : files.map(\.lastPathComponent).sorted().joined(separator: ", ")
        }

        public var errorDescription: String? {
            switch self {
            case .noAssetMap:
                return String(localized: "No ASSETMAP found — select the folder that contains the DCP (ASSETMAP, CPL, PKL…).")
            case .noCPL:
                return String(localized: "No composition playlist (CPL) found in this DCP.")
            case .encrypted:
                return String(localized: "This DCP is encrypted and no content keys were found. Load its key file (.keys.json or an EasyDCP .dcpdig digest) to unlock it.")
            case .conflictingKeys(let count, let files):
                return String(localized: "Key files disagree about \(String(count)) of this DCP's content keys, and the package could not settle it: its track files are missing, unreadable, or show no encrypted frame within their first 20,000 KLV items. Key files involved: \(Self.names(files)).")
            case .keysDoNotOpenPackage(let count, let package):
                return String(localized: "None of the key values found for \(String(count)) of this DCP's content keys opens it (\(package)). The package or its keys do not match — nothing was changed.")
            case .badXML(let m):
                return String(localized: "The DCP metadata could not be parsed: \(m)")
            }
        }
    }

    /// One KeyId of a package the key files disagreed about, settled by the
    /// package's own track file.
    public struct KeyDisagreement: Sendable, Equatable {
        public var keyID: UUID
        /// Files whose value opened this package's track file.
        public var opening: [URL]
        /// Files whose value did not.
        public var notOpening: [URL]
    }

    public struct ImportResult {
        public var composition: DCPComposition
        /// Every composition (CPL) in the package, subtitled-first. Single-CPL
        /// packages hold exactly one entry. The reel editor turns these into
        /// CPL tabs.
        public var compositions: [DCPComposition] = []
        /// One merged subtitle track per subtitled composition (CPL), times
        /// rebased to the composition timeline.
        public var tracks: [Track]
        /// Resolved AES-128 content keys for an encrypted package, keyed by
        /// the CPL KeyId. Kept OUT of `DCPComposition` on purpose — the
        /// composition is Codable and persists into the project document;
        /// content keys must never be serialized there.
        public var contentKeys: [UUID: Data] = [:]
        /// Where key files disagreed about one of this package's KeyIds and
        /// one value opened its track file: which files held that value and
        /// which held a value that did not. A fact about THIS package only —
        /// it is not authenticated, so this is never a reason to delete a
        /// file; show it beside the package's name and CPL id, if at all.
        public var keyDisagreements: [KeyDisagreement] = []

        /// Key files whose value did not open this package where another
        /// value did (from `keyDisagreements`).
        public var keyFilesNotOpeningThisPackage: [URL] {
            Array(Set(keyDisagreements.flatMap(\.notOpening))).sorted { $0.path < $1.path }
        }

        /// The key for a specific asset (nil for plaintext assets).
        public func contentKey(for asset: DCPAssetRef?) -> Data? {
            asset?.keyID.flatMap { contentKeys[$0] }
        }
    }

    // MARK: Entry

    /// `keyBundle` — explicit content keys for an encrypted package (from the
    /// unlock prompt). When nil, sibling `.keys.json`/`.dcpdig` files and the
    /// app keystore are searched automatically.
    public static func read(packageURL: URL, keyBundle: DCPKeyBundle? = nil) throws -> ImportResult {
        let root = try locatePackageRoot(packageURL)
        let assetPaths = try parseAssetMap(root: root)
        let cplDocs = findCPLs(root: root, assetPaths: assetPaths)
        guard !cplDocs.isEmpty else { throw ReadError.noCPL }
        var compositions = try cplDocs.map { try parseCPL($0.0) }
        for i in compositions.indices { compositions[i].packagePath = root.path }
        // The "main" composition (playback, singular accessors): the first
        // with subtitle assets, else the first CPL. Subtitled-first ordering
        // also makes the reel editor's tabs land in a sensible order.
        compositions.sort { a, b in
            let aSubs = a.reels.contains { $0.subtitle != nil }
            let bSubs = b.reels.contains { $0.subtitle != nil }
            return aSubs != bSubs ? aSubs : a.title < b.title
        }
        var composition = compositions[0]
        let pklHashes = parsePKLHashes(root: root, assetPaths: assetPaths)

        // Resolve asset file paths (per composition — each CPL references its
        // own subtitle assets; picture/sound are usually shared).
        for c in compositions.indices {
            for (r, reel) in compositions[c].reels.enumerated() {
                for keyPath in [\DCPReel.picture, \DCPReel.sound, \DCPReel.subtitle] {
                    guard var asset = reel[keyPath: keyPath] else { continue }
                    if let rel = assetPaths[asset.uuid] {
                        asset.packagePath = rel
                        asset.filePath = root.appendingPathComponent(rel).path
                    }
                    if asset.hashB64 == nil { asset.hashB64 = pklHashes[asset.uuid] }
                    switch keyPath {
                    case \DCPReel.picture: compositions[c].reels[r].picture = asset
                    case \DCPReel.sound: compositions[c].reels[r].sound = asset
                    default: compositions[c].reels[r].subtitle = asset
                    }
                }
            }
        }
        // Encrypted package? Resolve every referenced KeyId to an AES key —
        // from the caller's bundle, sibling key files, or the keystore. After
        // the paths above: where those disagree about a KeyId, the asset's
        // own file decides, never which bundle was listed first.
        let neededKeyIDs = Set(compositions
            .flatMap(\.reels)
            .flatMap { [$0.picture, $0.sound, $0.subtitle] }
            .compactMap { $0?.keyID })
        var contentKeys: [UUID: Data] = [:]
        var disagreements: [KeyDisagreement] = []
        if !neededKeyIDs.isEmpty {
            var sources = keyBundle.map { [DCPContentKeyResolver.Source(bundle: $0)] } ?? []
            sources += discoverKeySources(near: root)
            let resolution = DCPContentKeyResolver.resolve(for: compositions, sources: sources)
            guard resolution.conflicts.isEmpty else {
                throw ReadError.conflictingKeys(count: resolution.conflicts.count,
                                                files: resolution.filesInConflict.sorted { $0.path < $1.path })
            }
            guard resolution.noValueOpens.isEmpty else {
                let cpls = compositions.map { "CPL urn:uuid:\($0.uuid.uuidString.lowercased())" }
                throw ReadError.keysDoNotOpenPackage(count: resolution.noValueOpens.count,
                                                     package: ([root.lastPathComponent] + cpls).joined(separator: ", "))
            }
            contentKeys = resolution.keys
            disagreements = resolution.disagreements
                .map { KeyDisagreement(keyID: $0.key,
                                       opening: $0.value.opening.sorted { $0.path < $1.path },
                                       notOpening: $0.value.notOpening.sorted { $0.path < $1.path }) }
                .sorted { $0.keyID.uuidString < $1.keyID.uuidString }
            guard contentKeys.count == neededKeyIDs.count else { throw ReadError.encrypted }
        }

        // Colour signalling, read from the picture essence descriptor. The
        // CPL itself carries none, so the only place it exists is the MXF —
        // and probing every reel would mean one asdcp-info subprocess per
        // reel on every import. One probe per composition is enough: a
        // package whose reels disagree about colour is malformed, and the
        // reel editor fills each asset's own `color` when it probes anyway.
        for c in compositions.indices where compositions[c].metadata.color == nil {
            guard let path = compositions[c].reels.compactMap({ $0.picture?.filePath }).first,
                  let probe = try? MXFProbe.probe(url: URL(fileURLWithPath: path)),
                  !probe.color.isEmpty else { continue }
            compositions[c].metadata.color = probe.color
            for r in compositions[c].reels.indices where compositions[c].reels[r].picture != nil {
                if compositions[c].reels[r].picture?.color == nil {
                    compositions[c].reels[r].picture?.color = probe.color
                }
            }
        }

        // Multi-reel compositions import their subtitles as one REEL-LOCAL
        // track per reel, auto-assigned to the reel (each reel starts at its
        // own zero); single-reel and single-composition packages keep the
        // merged composition-time behavior.
        var tracks: [Track] = []
        for i in compositions.indices {
            tracks.append(contentsOf: try importSubtitleTracks(composition: &compositions[i],
                                                               contentKeys: contentKeys))
        }
        composition = compositions[0]
        return ImportResult(composition: composition, compositions: compositions,
                            tracks: tracks, contentKeys: contentKeys,
                            keyDisagreements: disagreements)
    }

    /// Key bundles that plausibly cover this package: sibling `.keys.json` /
    /// `.dcpdig` files next to the package folder (package-named ones first),
    /// then everything in the app keystore.
    public static func discoverKeyBundles(near root: URL) -> [DCPKeyBundle] {
        siblingKeyBundles(near: root).map(\.bundle) + DCPKeyBundle.allStored()
    }

    /// The same key files as `discoverKeyBundles`, each with its URL, plus
    /// the keys salvaged from keystore files the reader refuses (used only
    /// where the essence confirms them) — so a resolution can say which file's
    /// value opened this package and which did not.
    public static func discoverKeySources(near root: URL) -> [DCPContentKeyResolver.Source] {
        siblingKeyBundles(near: root).map { DCPContentKeyResolver.Source(bundle: $0.bundle, url: $0.url) }
            + DCPContentKeyResolver.keystoreSources()
    }

    /// Only the key files sitting beside the package, each with the URL it came
    /// from.
    ///
    /// Split out from `discoverKeyBundles` so a caller can tell WHERE a key was
    /// found. That distinction is not cosmetic: the keystore holds a copy of
    /// every package ever encrypted on this Mac, so moving the file beside a
    /// package away does not lock it here — and an operator who tries exactly
    /// that, as a test, needs to be told which of the two answered.
    public static func siblingKeyBundles(near root: URL) -> [(url: URL, bundle: DCPKeyBundle)] {
        var bundles: [(url: URL, bundle: DCPKeyBundle)] = []
        let parent = root.deletingLastPathComponent()
        let packageName = root.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        let candidates = names
            .filter { $0.hasSuffix(".keys.json") || $0.lowercased().hasSuffix(".dcpdig") }
            .sorted { a, b in
                (a.hasPrefix(packageName) ? 0 : 1, a) < (b.hasPrefix(packageName) ? 0 : 1, b)
            }
        for name in candidates {
            let url = parent.appendingPathComponent(name)
            if let bundle = try? DCPKeyBundle.loadAny(from: url) {
                bundles.append((url, bundle))
            }
        }
        return bundles
    }

    // MARK: ASSETMAP

    static func locatePackageRoot(_ url: URL) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { throw ReadError.noAssetMap }
        let dir = isDir.boolValue ? url : url.deletingLastPathComponent()
        for name in ["ASSETMAP", "ASSETMAP.xml"] where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
            return dir
        }
        throw ReadError.noAssetMap
    }

    /// UUID → relative path for every asset the package physically ships.
    static func parseAssetMap(root: URL) throws -> [UUID: String] {
        let fm = FileManager.default
        let url = ["ASSETMAP", "ASSETMAP.xml"]
            .map { root.appendingPathComponent($0) }
            .first { fm.fileExists(atPath: $0.path) }!
        let doc: XMLDocument
        do {
            doc = try UntrustedXML.document(contentsOf: url)
        } catch {
            throw ReadError.badXML("ASSETMAP: \(error.localizedDescription)")
        }
        var map: [UUID: String] = [:]
        for asset in descendants(of: doc.rootElement(), local: "Asset") {
            guard let id = firstText(asset, local: "Id").flatMap(parseURNUUID) else { continue }
            if let path = descendants(of: asset, local: "Path").first?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty,
               let inside = pathInsidePackage(path, root: root) {
                map[id] = inside
            }
        }
        return map
    }

    /// `path` if it names something inside the package folder, else nil.
    ///
    /// The ASSETMAP is the package's own say-so, and it used to be trusted
    /// whole: `<Path>../../Library/…</Path>` or an absolute path made the
    /// reader hash, parse and play files outside the folder the operator
    /// opened (security review 2026-12-01, L5). ST 429-9 paths are relative
    /// to the volume, so an absolute path, a URL, a `..` component or a NUL
    /// is not a path this reader follows — the asset is then simply absent,
    /// as it is in a version file that ships without it. Symbolic links
    /// inside the package are still followed, as they always were.
    static func pathInsidePackage(_ path: String, root: URL) -> String? {
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\0"),
              !path.contains("://"), !path.contains("\\") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains("..") else { return nil }
        let base = root.standardizedFileURL.path
        let resolved = root.appendingPathComponent(path).standardizedFileURL.path
        guard resolved.hasPrefix(base.hasSuffix("/") ? base : base + "/") else { return nil }
        return path
    }

    /// The hash a packing list beside `file` records for asset `uuid`, or nil.
    ///
    /// For a track file that reached the composition without its package — a
    /// Bin asset, a linked MXF — so a copy-mode export doesn't read a 60 GB
    /// picture over the network just to learn a hash its own PKL states. The
    /// PKL is believed only when it lists the same byte count and the file has
    /// not been written since the PKL was: anything else is hashed.
    public static func siblingPackingListHash(forAsset uuid: UUID, file: URL) -> String? {
        let fm = FileManager.default
        guard let fileAttrs = try? fm.attributesOfItem(atPath: file.path),
              let fileSize = (fileAttrs[.size] as? NSNumber)?.int64Value,
              let fileDate = fileAttrs[.modificationDate] as? Date else { return nil }
        let folder = file.deletingLastPathComponent()
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names.sorted() where name.lowercased().hasSuffix(".xml") {
            let url = folder.appendingPathComponent(name)
            // A PKL is a few KB; anything large is not one, and not worth parsing.
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let size = (attrs[.size] as? NSNumber)?.intValue, size < 4 << 20,
                  let pklDate = attrs[.modificationDate] as? Date,
                  fileDate.timeIntervalSince(pklDate) <= 2,
                  let doc = try? UntrustedXML.document(contentsOf: url),
                  doc.rootElement()?.localName == "PackingList" else { continue }
            for asset in descendants(of: doc.rootElement(), local: "Asset") {
                guard firstText(asset, local: "Id").flatMap(parseURNUUID) == uuid,
                      firstText(asset, local: "Size")
                        .flatMap({ Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) == fileSize,
                      let hash = firstText(asset, local: "Hash")?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      !hash.isEmpty else { continue }
                return hash
            }
        }
        return nil
    }

    /// Asset hashes from the source package's PKL (base64 SHA-1) so copy-mode
    /// exports don't re-hash multi-GB MXFs.
    static func parsePKLHashes(root: URL, assetPaths: [UUID: String]) -> [UUID: String] {
        var hashes: [UUID: String] = [:]
        let candidates = Set(assetPaths.values.filter { $0.lowercased().hasSuffix(".xml") })
            .union((try? FileManager.default.contentsOfDirectory(atPath: root.path))?
                .filter { $0.lowercased().hasSuffix(".xml") } ?? [])
        for rel in candidates {
            guard let doc = try? UntrustedXML.document(contentsOf: root.appendingPathComponent(rel)),
                  doc.rootElement()?.localName == "PackingList" else { continue }
            for asset in descendants(of: doc.rootElement(), local: "Asset") {
                if let id = firstText(asset, local: "Id").flatMap(parseURNUUID),
                   let hash = firstText(asset, local: "Hash") {
                    hashes[id] = hash
                }
            }
        }
        return hashes
    }

    // MARK: CPL

    /// Finds the CPL among the package's XML files (root CompositionPlaylist).
    static func findCPL(root: URL, assetPaths: [UUID: String]) throws -> (XMLDocument, URL) {
        guard let first = findCPLs(root: root, assetPaths: assetPaths).first else {
            throw ReadError.noCPL
        }
        return first
    }

    /// Every CompositionPlaylist in the package (multi-CPL packages carry
    /// several — e.g. a subtitled CPL plus an XX subtitle-free one), sorted
    /// by filename for determinism.
    static func findCPLs(root: URL, assetPaths: [UUID: String]) -> [(XMLDocument, URL)] {
        var candidates = Set(assetPaths.values.filter { $0.lowercased().hasSuffix(".xml") })
        // Also sweep the folder — some packages list assets loosely.
        if let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) {
            for n in names where n.lowercased().hasSuffix(".xml") { candidates.insert(n) }
        }
        var found: [(XMLDocument, URL)] = []
        for rel in candidates.sorted() {
            let url = root.appendingPathComponent(rel)
            guard let doc = try? UntrustedXML.document(contentsOf: url),
                  doc.rootElement()?.localName == "CompositionPlaylist" else { continue }
            found.append((doc, url))
        }
        return found
    }

    static func parseCPL(_ doc: XMLDocument) throws -> DCPComposition {
        guard let rootElem = doc.rootElement() else { throw ReadError.badXML("empty CPL") }
        let ns = rootElem.namespaces?.compactMap(\.stringValue).joined(separator: " ")
            ?? rootElem.uri ?? ""
        let standard: DCPStandard = ns.lowercased().contains("smpte") ? .smpte : .interop

        var composition = DCPComposition(
            uuid: firstText(rootElem, local: "Id").flatMap(parseURNUUID) ?? UUID(),
            standard: standard,
            title: firstText(rootElem, local: "ContentTitleText") ?? "Untitled",
            contentKind: firstText(rootElem, local: "ContentKind") ?? "feature",
            issuer: firstText(rootElem, local: "Issuer") ?? "")

        for reelElem in descendants(of: rootElem, local: "Reel") {
            var reel = DCPReel(uuid: firstText(reelElem, local: "Id").flatMap(parseURNUUID) ?? UUID())
            if let e = descendants(of: reelElem, local: "MainPicture").first
                ?? descendants(of: reelElem, local: "MainStereoscopicPicture").first {
                reel.picture = try parseAsset(e, kind: .picture)
            }
            if let e = descendants(of: reelElem, local: "MainSound").first {
                reel.sound = try parseAsset(e, kind: .sound)
            }
            if let e = descendants(of: reelElem, local: "MainSubtitle").first {
                reel.subtitle = try parseAsset(e, kind: .subtitle)
            }
            if let e = descendants(of: reelElem, local: "MainMarkers").first {
                reel.markers = parseMarkers(e)
            }
            composition.reels.append(reel)
        }
        guard !composition.reels.isEmpty else { throw ReadError.badXML("CPL has no reels") }

        adoptDeclaredEditRate(&composition.reels)

        // Composition edit rate: the first picture's, else first subtitle's.
        if let rate = composition.reels.compactMap({ $0.picture ?? $0.subtitle ?? $0.sound }).first {
            composition.editRateNum = rate.editRateNum
            composition.editRateDen = rate.editRateDen
        }
        // The CPL's subtitle language, read from its ISDCF title
        // (AQuietSea_SHR_S-239_EN-FR_… → FR, …_EN-XX_… → XX), upper-cased
        // and the first code only, because it is compared and written back.
        //
        // Into `titleLanguage`, NOT `language`. `language` means "the operator
        // chose this", and writing the title's code there made an imported
        // `…_IT-XX_…` OV look like a deliberate "no subtitles" choice — so
        // adding an English subtitle to it still exported as `IT-XX`, silently
        // contradicting the name field the operator had typed. What a package
        // calls itself is a claim to be checked, not a decision to inherit.
        let parsedTitle = ISDCFNameParser.parse(composition.title)
        if let lang = parsedTitle.subtitleLanguage, !lang.isEmpty {
            composition.titleLanguage = lang
            composition.titleSubtitleLanguages = parsedTitle.subtitleLanguages
        }
        composition.metadata = parseCompositionMetadata(rootElem)
        return composition
    }

    // MARK: Composition metadata (429-7 ContentVersion/RatingList, ST 429-16, RDD 52)

    /// Parses the CPL's metadata into `DCPCompositionMetadata`. Namespace-
    /// agnostic throughout (the 429-16 asset is usually `meta:`-prefixed) and
    /// omission-preserving: an element the CPL does not carry stays nil.
    static func parseCompositionMetadata(_ rootElem: XMLElement) -> DCPCompositionMetadata {
        var meta = DCPCompositionMetadata()

        // 429-7 ContentVersion (SMPTE and InterOp).
        if let cv = firstChild(rootElem, local: "ContentVersion") {
            meta.contentVersionId = firstText(cv, local: "Id")
            meta.contentVersionLabelText = firstText(cv, local: "LabelText")
        }

        // 429-7 RatingList (both standards). A present-but-empty list means
        // "declared: no ratings" (empty array); no list at all stays nil.
        if let list = firstChild(rootElem, local: "RatingList") {
            var ratings: [DCPCompositionMetadata.Rating] = []
            for child in list.children ?? [] {
                guard let r = child as? XMLElement, r.localName == "Rating" else { continue }
                ratings.append(.init(agency: firstText(r, local: "Agency") ?? "",
                                     rating: firstText(r, local: "Label") ?? ""))
            }
            meta.ratings = ratings
        }

        // ST 429-16 CompositionMetadataAsset (SMPTE only — InterOp CPLs don't
        // carry it). It lives in reel 1's AssetList when present.
        if let asset = descendants(of: rootElem, local: "CompositionMetadataAsset").first {
            // Its own Id is a DIRECT child, so an Id nested in an extension or
            // an MCA sub-descriptor is never taken for it.
            if let id = firstText(asset, local: "Id"), !id.isEmpty {
                meta.compositionMetadataAssetId = id
            }
            meta.fullContentTitleText = firstText(asset, local: "FullContentTitleText")
            meta.releaseTerritory = firstText(asset, local: "ReleaseTerritory")
            meta.chain = firstText(asset, local: "Chain")
            meta.distributor = firstText(asset, local: "Distributor")
            meta.facility = firstText(asset, local: "Facility")
            meta.versionNumber = firstText(asset, local: "VersionNumber").flatMap(Int.init)
            if let lum = firstChild(asset, local: "Luminance") {
                meta.luminanceValue = lum.stringValue.flatMap {
                    Double($0.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                meta.luminanceUnits = lum.attribute(forName: "units")?.stringValue
            }
            meta.mainSoundConfiguration = firstText(asset, local: "MainSoundConfiguration")
            if let rate = firstText(asset, local: "MainSoundSampleRate") {
                meta.mainSoundSampleRateHz = rate.split(separator: " ").first.flatMap { Int($0) }
            }
            if let stored = firstChild(asset, local: "MainPictureStoredArea") {
                meta.mainPictureStoredWidth = firstText(stored, local: "Width").flatMap(Int.init)
                meta.mainPictureStoredHeight = firstText(stored, local: "Height").flatMap(Int.init)
            }
            if let active = firstChild(asset, local: "MainPictureActiveArea") {
                meta.mainPictureActiveWidth = firstText(active, local: "Width").flatMap(Int.init)
                meta.mainPictureActiveHeight = firstText(active, local: "Height").flatMap(Int.init)
            }
            meta.mainPictureActiveAspectRatio = firstText(asset, local: "MainPictureActiveAspectRatio")
            if let langs = firstText(asset, local: "MainSubtitleLanguageList") {
                meta.mainSubtitleLanguageList = langs
                    .split { $0 == " " || $0 == "," }.map(String.init)
            }
        }

        meta.declaresBv21 = declaresBv21Profile(rootElem)
        return meta
    }

    /// RDD 52 §8.6.3: the composition declares the Bv2.1 constraints profile
    /// only when it carries the exact ExtensionMetadata triple — scope
    /// "http://isdcf.com/ns/cplmd/app", Name "Application", property
    /// "DCP Constraints Profile" = "SMPTE-RDD-52:2020-Bv2.1".
    static func declaresBv21Profile(_ rootElem: XMLElement) -> Bool {
        for ext in descendants(of: rootElem, local: "ExtensionMetadata") {
            guard ext.attribute(forName: "scope")?.stringValue == "http://isdcf.com/ns/cplmd/app",
                  firstText(ext, local: "Name") == "Application" else { continue }
            for prop in descendants(of: ext, local: "Property") {
                if firstText(prop, local: "Name") == "DCP Constraints Profile",
                   firstText(prop, local: "Value") == "SMPTE-RDD-52:2020-Bv2.1" {
                    return true
                }
            }
        }
        return false
    }

    /// ST 429-7 `MainMarkers` → `DCPMarkerSet`.
    ///
    /// Deliberately lenient about the label. The registry we model covers the
    /// twelve standard labels, but `Label` is `xs:string` with an open `scope`
    /// attribute, so a third-party package may legally carry a private marker.
    /// Dropping those silently is right — we cannot round-trip what we do not
    /// understand — but throwing on them would refuse to open an otherwise
    /// valid DCP, which is much worse.
    ///
    /// Offsets are reel-relative in that reel's edit units, matching how the
    /// writer emits them and how `DCPMarker` stores them.
    static func parseMarkers(_ elem: XMLElement) -> [DCPMarker]? {
        var markers: [DCPMarker] = []
        for markerElem in descendants(of: elem, local: "Marker") {
            guard let raw = firstText(markerElem, local: "Label")?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  let label = DCPMarkerLabel(rawValue: raw.uppercased()),
                  let offsetText = firstText(markerElem, local: "Offset"),
                  let offset = Int(offsetText.trimmingCharacters(in: .whitespacesAndNewlines))
            else { continue }
            let note = firstText(markerElem, local: "AnnotationText")
            markers.append(DCPMarker(label: label,
                                     offsetEditUnits: max(0, offset),
                                     annotation: note?.isEmpty == true ? nil : note))
        }
        // An empty MarkerList is legal (minOccurs="0") but carries nothing, so
        // report "no markers" rather than an empty set the UI would show as a
        // marker track with no markers in it.
        return markers.isEmpty ? nil : markers
    }

    /// Sentinel for "this asset element declared no EditRate". `<EditRate>` is
    /// required by both CPL schemas, so it should never fire — but when it
    /// does, defaulting to 24/1 states a frame rate the package never claimed,
    /// and a 25 fps package then reads as 24 fps with nothing said.
    /// `adoptDeclaredEditRate` resolves every sentinel from a sibling before
    /// any ref escapes the parser.
    static let undeclaredEditRate = (num: 0, den: 0)

    /// Gives every asset that declared no EditRate the one its siblings did.
    ///
    /// A CPL states the same edit rate on all of a reel's assets, so a single
    /// declared value settles the whole composition. Only when not one asset
    /// in the package declared one does this fall back to 24/1 — at which
    /// point the CPL is invalid against its own schema and any number is a
    /// guess, so it takes the historical one rather than inventing a new
    /// failure mode. Total by construction: no ref leaves here holding the
    /// sentinel.
    static func adoptDeclaredEditRate(_ reels: inout [DCPReel]) {
        let declared = reels
            .flatMap { [$0.picture, $0.sound, $0.subtitle] }
            .compactMap { $0 }
            .first { $0.editRateNum != undeclaredEditRate.num || $0.editRateDen != undeclaredEditRate.den }
        let (num, den) = declared.map { ($0.editRateNum, $0.editRateDen) } ?? (24, 1)

        for i in reels.indices {
            func fix(_ ref: inout DCPAssetRef?) {
                guard var r = ref,
                      r.editRateNum == undeclaredEditRate.num,
                      r.editRateDen == undeclaredEditRate.den else { return }
                r.editRateNum = num
                r.editRateDen = den
                ref = r
            }
            fix(&reels[i].picture)
            fix(&reels[i].sound)
            fix(&reels[i].subtitle)
        }
    }

    /// The largest edit-unit count and edit-rate term a CPL may state.
    ///
    /// The schema leaves both unbounded, and the numbers went straight into
    /// arithmetic: `<EditRate>0 1</EditRate>` divided a reel offset by zero
    /// and the infinite result trapped `Int64(_:)`; an IntrinsicDuration of
    /// Int.min overflowed `intrinsic - entry` (security review 2026-12-02,
    /// L-1). 2^31 − 1 edit units is a year at 60 fps; a rate term past a
    /// million (48000/1 is the largest real one) is not a rate.
    static let maxEditUnits = Int(Int32.max)
    static let maxRateTerm = 1_000_000

    private static func parseAsset(_ elem: XMLElement, kind: DCPAssetKind) throws -> DCPAssetRef {
        let (num, den) = firstText(elem, local: "EditRate").flatMap(parseRate)
            ?? undeclaredEditRate
        if (num, den) != undeclaredEditRate {
            guard (1...maxRateTerm).contains(num), (1...maxRateTerm).contains(den) else {
                throw ReadError.badXML("\(kind.rawValue) EditRate \(num) \(den) is not an edit rate")
            }
        }
        func editUnits(_ name: String) throws -> Int? {
            guard let text = firstText(elem, local: name) else { return nil }
            // Unparseable stays as before (absent); a number out of range is
            // an error rather than a crash further on.
            guard let value = Int(text) else { return nil }
            guard (0...maxEditUnits).contains(value) else {
                throw ReadError.badXML("\(kind.rawValue) \(name) \(value) is out of range")
            }
            return value
        }
        let intrinsic = try editUnits("IntrinsicDuration") ?? 0
        let entry = try editUnits("EntryPoint") ?? 0
        let duration = try editUnits("Duration") ?? max(intrinsic - entry, 0)
        var ref = DCPAssetRef(
            uuid: firstText(elem, local: "Id").flatMap(parseURNUUID) ?? UUID(),
            kind: kind,
            editRateNum: num, editRateDen: den,
            intrinsicDuration: intrinsic, entryPoint: entry, duration: duration,
            language: firstText(elem, local: "Language"),
            annotation: firstText(elem, local: "AnnotationText"),
            keyID: firstText(elem, local: "KeyId").flatMap(parseURNUUID))
        ref.frameRateRaw = firstText(elem, local: "FrameRate")
        ref.aspectRaw = firstText(elem, local: "ScreenAspectRatio")
        ref.hashB64 = firstText(elem, local: "Hash")
        return ref
    }

    // MARK: Subtitle extraction

    /// Metadata key marking a track as reel-local: its cue times are relative
    /// to the start of the composition reel it is assigned to (each reel
    /// starts at its own zero — the easyDCP / Annotation Edit editing model).
    /// Unmarked tracks are composition-time.
    public static let reelLocalMetadataKey = "dcp_reel_local"

    /// Metadata key holding the track's own reel assignment (0-based reel
    /// index, as a decimal string). The assignment lives on the TRACK, not
    /// only in the composition's subtitle slot: a reel has one slot but a
    /// project routinely holds several tracks per reel (one per language),
    /// and pointing the slot at a second track must not un-assign the first.
    public static let reelIndexMetadataKey = "dcp_reel_index"

    /// Metadata key naming the composition (CPL uuid) the reel index refers
    /// to. Multi-CPL projects can hold different reel structures per CPL;
    /// this keeps a track's assignment anchored to its own composition. Absent
    /// = the project's main composition.
    public static let reelCompositionMetadataKey = "dcp_reel_cpl"

    /// Metadata key holding the path of the file these cues were READ from —
    /// the reel's 429-5 MXF or bare CineCanvas XML.
    ///
    /// The importer re-points a reel's subtitle slot at the parsed track, so
    /// the composition stops naming the packaged file the moment it is read;
    /// without this the project could no longer say which asset a subtitle
    /// came out of, and "Unwrap Essence" had nothing to unwrap.
    public static let sourceAssetMetadataKey = "dcp_source_asset"

    static func importSubtitleTracks(composition: inout DCPComposition,
                                     contentKeys: [UUID: Data] = [:]) throws -> [Track] {
        if composition.reels.count > 1 {
            return try importPerReelSubtitleTracks(composition: &composition,
                                                   contentKeys: contentKeys)
        }
        var merged: Track?
        // Which files fed the merged track. Recorded only when there is
        // exactly one: naming the first of several would claim the whole
        // track came out of reel 1's asset.
        var sourcePaths: [String] = []
        let offsets = composition.reelOffsets

        for (index, reel) in composition.reels.enumerated() {
            guard let subtitle = reel.subtitle, let path = subtitle.filePath else { continue }
            guard var reelTrack = try readReelSubtitleTrack(
                url: URL(fileURLWithPath: path),
                contentKey: subtitle.keyID.flatMap { contentKeys[$0] }) else { continue }

            // Rebase reel-local cue times onto the composition timeline.
            let offsetSeconds = Double(offsets[index] - (subtitle.entryPoint)) / composition.editRate
            if offsetSeconds != 0 {
                // Only a decoded project can still hold a rate the parser
                // refuses; its shift must not trap either (L-1).
                guard offsetSeconds.isFinite, abs(offsetSeconds * 1000) < Timecode.frameLimit else {
                    throw ReadError.badXML("reel \(index + 1) starts at an impossible time")
                }
                for i in reelTrack.subtitles.indices {
                    let fr = reelTrack.subtitles[i].startTime.frameRate
                    let shift = Int64((offsetSeconds * fr.value).rounded())
                    reelTrack.subtitles[i].startTime = Timecode(
                        totalFrames: reelTrack.subtitles[i].startTime.totalFrames + shift, frameRate: fr)
                    reelTrack.subtitles[i].endTime = Timecode(
                        totalFrames: reelTrack.subtitles[i].endTime.totalFrames + shift, frameRate: fr)
                }
            }

            sourcePaths.append(path)
            if merged == nil {
                reelTrack.name = String(format: String(localized: "%@ — DCP subtitles"), composition.title)
                merged = reelTrack
            } else {
                merged?.subtitles.append(contentsOf: reelTrack.subtitles)
            }
        }
        if var track = merged {
            track.subtitles.sort { $0.startTime.seconds < $1.startTime.seconds }
            // Which CPL these cues came out of. The per-reel path above stamps
            // this; the merged path did not, and the omission was invisible
            // until a package carried SEVERAL CPLs that were each single-reel
            // — a feature with one reel per language version. Nothing could
            // then tell the three parsed tracks apart, so every one of them
            // was treated as belonging to no composition, and
            // `SubtitleTimebase` dropped all of them: no cues on the picture,
            // and a timeline subtitle lane with nothing to draw.
            track.metadata[Self.reelCompositionMetadataKey] = composition.uuid.uuidString
            if sourcePaths.count == 1 {
                track.metadata[Self.sourceAssetMetadataKey] = sourcePaths[0]
            }
            return [track]
        }
        return []
    }

    /// Multi-reel import: one track per subtitled reel, with the reel's own
    /// reel-local cue times (each reel starts at its own zero). The reel's
    /// subtitle slot is re-pointed at the track — an authored project-track
    /// assignment — so the user's edits flow back into the export instead of
    /// passing the source MXF through verbatim. A reel whose subtitle can't
    /// be parsed keeps its file reference (passthrough fallback).
    static func importPerReelSubtitleTracks(composition: inout DCPComposition,
                                            contentKeys: [UUID: Data] = [:]) throws -> [Track] {
        var tracks: [Track] = []
        for index in composition.reels.indices {
            guard let subtitle = composition.reels[index].subtitle,
                  let path = subtitle.filePath else { continue }
            guard var track = try readReelSubtitleTrack(
                url: URL(fileURLWithPath: path),
                contentKey: subtitle.keyID.flatMap { contentKeys[$0] }) else { continue }
            // No rebase: a reel's timed-text document — 428-7 or CineCanvas —
            // is already reel-local, which is exactly this editing model. The
            // reader briefly subtracted the reel's composition offset from
            // SMPTE documents, the mirror of the writer's addition; the pair
            // round-tripped cleanly, which is why the error only ever showed
            // up in someone else's player. Reading a correctly-written
            // package that way puts reel 2 one reel-1 duration early.
            track.name = "\(composition.title) — R\(index + 1) subtitles"
            track.metadata[Self.reelLocalMetadataKey] = "1"
            track.metadata[Self.reelIndexMetadataKey] = String(index)
            track.metadata[Self.reelCompositionMetadataKey] = composition.uuid.uuidString
            track.metadata[Self.sourceAssetMetadataKey] = path
            tracks.append(track)
            // Auto-assign: the reel's subtitle slot now points at the track
            // (authored project source, drives the composition-based export).
            composition.reels[index].subtitle = DCPAssetRef.projectSubtitle(
                trackID: track.id,
                editRateNum: composition.editRateNum,
                editRateDen: max(composition.editRateDen, 1),
                duration: composition.reels[index].durationEditUnits,
                language: track.language.rawValue.isEmpty ? nil : track.language.rawValue)
        }
        return tracks
    }

    /// Reads one reel's subtitle file (bare InterOp XML or SMPTE MXF-wrapped
    /// 429-5) into a track with its reel-local cue times untouched.
    private static func readReelSubtitleTrack(url: URL, contentKey: Data?) throws -> Track? {
        var data = try Data(contentsOf: url)
        if data.prefix(4) == Data([0x06, 0x0E, 0x2B, 0x34]) {
            data = try MXFKLVReader.extractSubtitleXML(from: url, contentKey: contentKey)
        }
        return try subtitleTracks(fromXML: data).first
    }

    /// Parses a DCP subtitle document — SMPTE ST 428-7 or InterOp — that has
    /// already been unwrapped from its MXF (or was delivered as bare XML).
    ///
    /// Public because importing a standalone subtitle MXF needs exactly this
    /// choice, and a second copy of it in the app layer would be one more place
    /// for the two schemas to drift apart.
    public static func subtitleTracks(fromXML data: Data) throws -> [Track] {
        if DCPSMPTEImporter.canImport(data) {
            return try DCPSMPTEImporter.import(data, options: nil)
        }
        return try DCPInterOpImporter.import(data, options: nil)
    }

    // MARK: XML helpers (namespace-agnostic)

    static func descendants(of node: XMLElement?, local: String) -> [XMLElement] {
        guard let node else { return [] }
        var out: [XMLElement] = []
        for child in node.children ?? [] {
            guard let elem = child as? XMLElement else { continue }
            if elem.localName == local { out.append(elem) }
            out.append(contentsOf: descendants(of: elem, local: local))
        }
        return out
    }

    /// Text of the first DIRECT child with the given local name.
    static func firstText(_ elem: XMLElement, local: String) -> String? {
        for child in elem.children ?? [] {
            if let e = child as? XMLElement, e.localName == local {
                return e.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    /// The first DIRECT child element with the given local name (namespace-
    /// agnostic), when the element itself — attributes, children — is needed.
    static func firstChild(_ elem: XMLElement, local: String) -> XMLElement? {
        for child in elem.children ?? [] {
            if let e = child as? XMLElement, e.localName == local { return e }
        }
        return nil
    }

    static func parseURNUUID(_ s: String) -> UUID? {
        UUID(uuidString: s.replacingOccurrences(of: "urn:uuid:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func parseRate(_ s: String) -> (Int, Int) {
        let parts = s.split(separator: " ").compactMap { Int($0) }
        if parts.count == 2, parts[1] > 0 { return (parts[0], parts[1]) }
        if parts.count == 1 { return (parts[0], 1) }
        return (24, 1)
    }
}
