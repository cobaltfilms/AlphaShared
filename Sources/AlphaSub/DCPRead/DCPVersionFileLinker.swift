import Foundation

// MARK: - Giving a Version File its Original Version back
//
// A VF ships only what it changes — a new subtitle track, a new dub — and
// references the picture and sound it reuses by UUID, expecting the OV to be
// present on the same drive. That is not a defect, it is the entire point of
// the format.
//
// Opening one on its own therefore produced "Reel 1 has no picture file
// assigned. Assign a picture MXF from Assets." — an instruction to hand-fix a
// package that has nothing wrong with it, offered to someone whose OV is very
// probably sitting in the next folder. This finds it.
//
// Matching is by asset UUID and nothing else. A UUID match is proof: the VF
// names exactly the assets it expects, and a package containing that UUID is
// by definition the package that owns it. Matching on folder names or ISDCF
// titles would guess, and guessing wrong here means playing the wrong picture.

public enum DCPVersionFileLinker {

    /// An asset a composition references but the package does not ship.
    public struct MissingAsset: Sendable, Equatable {
        public let compositionIndex: Int
        public let reelIndex: Int
        public let kind: DCPAssetKind
        public let uuid: UUID
    }

    /// Everything the compositions reference that has no file behind it.
    ///
    /// `filePath` is set by the reader only for assets its own ASSETMAP
    /// places, so "no path" is precisely "not in this package".
    public static func missingAssets(in compositions: [DCPComposition]) -> [MissingAsset] {
        var out: [MissingAsset] = []
        for (c, composition) in compositions.enumerated() {
            for (r, reel) in composition.reels.enumerated() {
                for asset in [reel.picture, reel.sound, reel.subtitle] {
                    guard let asset, asset.filePath == nil else { continue }
                    // A subtitle slot re-pointed at a project track is authored
                    // content with no file by design, not a missing asset.
                    if asset.sourceTrackID != nil { continue }
                    out.append(MissingAsset(compositionIndex: c, reelIndex: r,
                                            kind: asset.kind, uuid: asset.uuid))
                }
            }
        }
        return out
    }

    /// True when this looks like a VF: it references track files it does not
    /// ship. Structural, not name-based — a re-wrapped OV keeps calling itself
    /// one, and the structure is what a player acts on.
    public static func isVersionFile(_ compositions: [DCPComposition]) -> Bool {
        !missingAssets(in: compositions).isEmpty
    }

    /// Folders worth searching for the OV, nearest first.
    ///
    /// Siblings of the VF, then the parent's siblings — a delivery drive is
    /// normally `…/DELIVERY/FILM_OV` beside `…/DELIVERY/FILM_VF_FR`, and one
    /// level further out covers `…/OV/` and `…/VF/` subfolders. Deliberately
    /// shallow: a validator may crawl a drive, but an import must not stall
    /// for a minute the first time someone opens a VF.
    public static func candidateRoots(near packageRoot: URL, limit: Int = 60) -> [URL] {
        let fm = FileManager.default
        let root = packageRoot.standardizedFileURL
        var seen: Set<String> = [root.path]
        var out: [URL] = []

        func consider(_ dir: URL) {
            guard out.count < limit else { return }
            let path = dir.standardizedFileURL.path
            guard !seen.contains(path) else { return }
            seen.insert(path)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
            guard hasAssetMap(dir) else { return }
            out.append(dir)
        }

        func children(of dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir,
                                          includingPropertiesForKeys: [.isDirectoryKey],
                                          options: [.skipsHiddenFiles])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }

        let parent = root.deletingLastPathComponent()
        for sibling in children(of: parent) { consider(sibling) }
        let grandparent = parent.deletingLastPathComponent()
        if grandparent.path != parent.path {
            for uncle in children(of: grandparent) {
                consider(uncle)
                for cousin in children(of: uncle) { consider(cousin) }
            }
        }
        return out
    }

    static func hasAssetMap(_ dir: URL) -> Bool {
        let fm = FileManager.default
        for name in ["ASSETMAP", "ASSETMAP.xml"]
        where fm.fileExists(atPath: dir.appendingPathComponent(name).path) {
            return true
        }
        return false
    }

    /// UUID → absolute file path for every asset a package physically ships.
    public static func assetIndex(of packageRoot: URL) -> [UUID: String] {
        guard let paths = try? DCPPackageReader.parseAssetMap(root: packageRoot) else { return [:] }
        var out: [UUID: String] = [:]
        for (uuid, relative) in paths {
            let url = packageRoot.appendingPathComponent(relative)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            out[uuid] = url.path
        }
        return out
    }

    /// Fills in every asset the given package can supply. Returns how many
    /// were resolved, so a caller can tell "this OV helped" from "wrong disc".
    @discardableResult
    public static func link(_ compositions: inout [DCPComposition],
                            using packageRoot: URL) -> Int {
        let index = assetIndex(of: packageRoot)
        guard !index.isEmpty else { return 0 }
        var resolved = 0
        for c in compositions.indices {
            for r in compositions[c].reels.indices {
                for keyPath in [\DCPReel.picture, \DCPReel.sound, \DCPReel.subtitle] {
                    guard var asset = compositions[c].reels[r][keyPath: keyPath],
                          asset.filePath == nil,
                          asset.sourceTrackID == nil,
                          let path = index[asset.uuid] else { continue }
                    asset.filePath = path
                    // The OV supplies the bytes; the path is outside this
                    // package, so `packagePath` stays nil rather than claiming
                    // a relative location inside the VF that does not exist.
                    compositions[c].reels[r][keyPath: keyPath] = asset
                    resolved += 1
                }
            }
        }
        return resolved
    }

    /// The result of trying to find the OV without asking.
    public struct AutoLinkResult: Sendable {
        /// The package the assets came from, if one was found.
        public let originalVersion: URL?
        public let resolvedCount: Int
        /// Assets still missing after linking — empty means fully playable.
        public let stillMissing: [MissingAsset]

        public var isComplete: Bool { stillMissing.isEmpty }
    }

    /// Searches nearby packages for whatever this one is missing and links the
    /// first that supplies anything.
    ///
    /// Stops at the first package that resolves something rather than merging
    /// several: a VF's assets come from one OV, and a drive holding two OVs of
    /// different films must never contribute a reel each.
    @discardableResult
    public static func autoLink(_ compositions: inout [DCPComposition],
                                packageRoot: URL) -> AutoLinkResult {
        let missing = missingAssets(in: compositions)
        guard !missing.isEmpty else {
            return AutoLinkResult(originalVersion: nil, resolvedCount: 0, stillMissing: [])
        }
        let wanted = Set(missing.map(\.uuid))
        for candidate in candidateRoots(near: packageRoot) {
            let index = assetIndex(of: candidate)
            guard !wanted.isDisjoint(with: Set(index.keys)) else { continue }
            let count = link(&compositions, using: candidate)
            return AutoLinkResult(originalVersion: candidate,
                                  resolvedCount: count,
                                  stillMissing: missingAssets(in: compositions))
        }
        return AutoLinkResult(originalVersion: nil, resolvedCount: 0, stillMissing: missing)
    }
}
