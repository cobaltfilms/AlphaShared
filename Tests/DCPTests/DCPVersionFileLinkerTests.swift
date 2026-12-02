import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// Opening a Version File on its own used to say "Reel 1 has no picture file
/// assigned. Assign a picture MXF from Assets." — an instruction to hand-repair
/// a package with nothing wrong with it, given to someone whose OV was in the
/// next folder. These pin the search that replaces it.
final class DCPVersionFileLinkerTests: XCTestCase {

    // MARK: Fixtures

    /// A package folder with an ASSETMAP placing `assets` (uuid → filename),
    /// and the files themselves on disk.
    @discardableResult
    private func makePackage(named name: String, in parent: URL,
                             assets: [(UUID, String)]) throws -> URL {
        let root = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var entries = ""
        for (uuid, file) in assets {
            try Data(repeating: 0x5A, count: 64).write(to: root.appendingPathComponent(file))
            entries += """
                <Asset>
                  <Id>urn:uuid:\(uuid.uuidString.lowercased())</Id>
                  <ChunkList><Chunk><Path>\(file)</Path></Chunk></ChunkList>
                </Asset>
            """
        }
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <AssetMap xmlns="http://www.smpte-ra.org/schemas/429-9/2007/AM">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <AssetList>\(entries)</AssetList>
        </AssetMap>
        """
        try xml.write(to: root.appendingPathComponent("ASSETMAP.xml"),
                      atomically: true, encoding: .utf8)
        return root
    }

    /// One reel referencing a picture and a sound that this package does not
    /// ship — which is what a VF's composition looks like after import.
    private func versionFileComposition(picture: UUID, sound: UUID) -> DCPComposition {
        var composition = DCPComposition(uuid: UUID(), standard: .smpte,
                                         title: "VF", contentKind: "feature", issuer: "test")
        var reel = DCPReel(uuid: UUID())
        reel.picture = DCPAssetRef(uuid: picture, kind: .picture, editRateNum: 24, editRateDen: 1,
                                   intrinsicDuration: 240, entryPoint: 0, duration: 240)
        reel.sound = DCPAssetRef(uuid: sound, kind: .sound, editRateNum: 24, editRateDen: 1,
                                 intrinsicDuration: 240, entryPoint: 0, duration: 240)
        composition.reels = [reel]
        return composition
    }

    private func tempDir() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("vf-linker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Detection

    func testAPackageMissingItsReferencedAssetsIsAVersionFile() {
        let comps = [versionFileComposition(picture: UUID(), sound: UUID())]
        XCTAssertTrue(DCPVersionFileLinker.isVersionFile(comps))
        XCTAssertEqual(DCPVersionFileLinker.missingAssets(in: comps).count, 2)
    }

    func testAFullyResolvedCompositionIsNotAVersionFile() {
        var comps = [versionFileComposition(picture: UUID(), sound: UUID())]
        comps[0].reels[0].picture?.filePath = "/tmp/p.mxf"
        comps[0].reels[0].sound?.filePath = "/tmp/s.mxf"
        XCTAssertFalse(DCPVersionFileLinker.isVersionFile(comps))
    }

    /// An authored subtitle slot points at a project track and has no file by
    /// design. Counting it as missing would make every edited package look
    /// like a VF and start a search for an OV that does not exist.
    func testAnAuthoredSubtitleSlotIsNotAMissingAsset() {
        var comps = [versionFileComposition(picture: UUID(), sound: UUID())]
        comps[0].reels[0].picture?.filePath = "/tmp/p.mxf"
        comps[0].reels[0].sound?.filePath = "/tmp/s.mxf"
        comps[0].reels[0].subtitle = DCPAssetRef.projectSubtitle(
            trackID: UUID(), editRateNum: 24, editRateDen: 1, duration: 240, language: "en")

        XCTAssertTrue(DCPVersionFileLinker.missingAssets(in: comps).isEmpty)
    }

    // MARK: Linking

    func testTheSiblingOVIsFoundWithoutBeingAsked() throws {
        let drive = try tempDir()
        let picture = UUID(), sound = UUID()
        try makePackage(named: "FILM_OV", in: drive,
                        assets: [(picture, "pic.mxf"), (sound, "snd.mxf")])
        let vf = try makePackage(named: "FILM_VF_FR", in: drive,
                                 assets: [(UUID(), "subs.mxf")])

        var comps = [versionFileComposition(picture: picture, sound: sound)]
        let result = DCPVersionFileLinker.autoLink(&comps, packageRoot: vf)

        XCTAssertEqual(result.originalVersion?.lastPathComponent, "FILM_OV")
        XCTAssertEqual(result.resolvedCount, 2)
        XCTAssertTrue(result.isComplete)
        XCTAssertTrue(comps[0].reels[0].picture?.filePath?.hasSuffix("FILM_OV/pic.mxf") ?? false)
        XCTAssertTrue(comps[0].reels[0].sound?.filePath?.hasSuffix("FILM_OV/snd.mxf") ?? false)
    }

    /// A drive holding two films must not contribute a reel each. Matching is
    /// by UUID, so an unrelated OV supplies nothing and is skipped.
    func testAnUnrelatedPackageIsNotUsedAsTheOV() throws {
        let drive = try tempDir()
        let picture = UUID(), sound = UUID()
        try makePackage(named: "OTHER_FILM_OV", in: drive,
                        assets: [(UUID(), "pic.mxf"), (UUID(), "snd.mxf")])
        let vf = try makePackage(named: "FILM_VF_FR", in: drive, assets: [(UUID(), "subs.mxf")])

        var comps = [versionFileComposition(picture: picture, sound: sound)]
        let result = DCPVersionFileLinker.autoLink(&comps, packageRoot: vf)

        XCTAssertNil(result.originalVersion)
        XCTAssertEqual(result.resolvedCount, 0)
        XCTAssertEqual(result.stillMissing.count, 2)
    }

    /// The OV one level out — `…/OV/FILM_OV` beside `…/VF/FILM_VF`, which is
    /// how deliveries are usually organised.
    func testTheOVIsFoundOneLevelOut() throws {
        let drive = try tempDir()
        let ovParent = drive.appendingPathComponent("OV", isDirectory: true)
        let vfParent = drive.appendingPathComponent("VF", isDirectory: true)
        try FileManager.default.createDirectory(at: ovParent, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vfParent, withIntermediateDirectories: true)
        let picture = UUID(), sound = UUID()
        try makePackage(named: "FILM_OV", in: ovParent,
                        assets: [(picture, "pic.mxf"), (sound, "snd.mxf")])
        let vf = try makePackage(named: "FILM_VF_FR", in: vfParent, assets: [(UUID(), "s.mxf")])

        var comps = [versionFileComposition(picture: picture, sound: sound)]
        let result = DCPVersionFileLinker.autoLink(&comps, packageRoot: vf)

        XCTAssertEqual(result.resolvedCount, 2)
        XCTAssertTrue(result.isComplete)
    }

    /// A partial OV resolves what it can and reports the rest, rather than
    /// claiming success or refusing everything.
    func testAPartialOVResolvesWhatItHasAndSaysWhatItDoesNot() throws {
        let drive = try tempDir()
        let picture = UUID(), sound = UUID()
        try makePackage(named: "FILM_OV", in: drive, assets: [(picture, "pic.mxf")])
        let vf = try makePackage(named: "FILM_VF_FR", in: drive, assets: [(UUID(), "s.mxf")])

        var comps = [versionFileComposition(picture: picture, sound: sound)]
        let result = DCPVersionFileLinker.autoLink(&comps, packageRoot: vf)

        XCTAssertEqual(result.resolvedCount, 1)
        XCTAssertFalse(result.isComplete)
        XCTAssertEqual(result.stillMissing.map(\.kind), [.sound])
    }

    /// An ASSETMAP entry whose file is absent must not be handed out as a
    /// resolved path — that turns "no picture" into "picture that fails to
    /// open", which is harder to diagnose, not easier.
    func testAnAssetMapEntryWithNoFileBehindItIsNotUsed() throws {
        let drive = try tempDir()
        let picture = UUID()
        let ov = try makePackage(named: "FILM_OV", in: drive, assets: [(picture, "pic.mxf")])
        try FileManager.default.removeItem(at: ov.appendingPathComponent("pic.mxf"))

        var comps = [versionFileComposition(picture: picture, sound: UUID())]
        XCTAssertEqual(DCPVersionFileLinker.link(&comps, using: ov), 0)
        XCTAssertNil(comps[0].reels[0].picture?.filePath)
    }

    // MARK: The real pair on this machine

    /// The VF and OV of the same film, side by side, as delivered. Skipped
    /// where they are not present.
    ///
    /// Both packages must carry their essence: a copy that holds only the XML
    /// of both packages legitimately resolves nothing for the OV. Which is
    /// itself the right behaviour — handing back a
    /// path to an MXF that is not on disk would turn "no picture" into
    /// "picture that fails to open", and that is harder to diagnose, not
    /// easier.
    func testRealVersionFileFindsItsRealOV() throws {
        // Side by side in ALPHASHARED_FIXTURES, under neutral folder names.
        let bases = [PrivateFixtures.fixturesRoot]
        let name = "feature-smpte-vf"
        let ovName = "feature-smpte-ov"
        // The pair is only usable where THIS VF's own OV has its essence: a
        // metadata-only OV copy (CPL/PKL/ASSETMAP, no MXFs) still indexes, and
        // some unrelated package next to it may well carry MXFs — so neither a
        // non-empty index nor "some sibling has essence" is the question. The
        // question is whether the film's own OV can supply picture and sound.
        let found = bases.first { base in
            let vf = base.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: vf.path) else { return false }
            let ov = base.appendingPathComponent(ovName)
            return DCPVersionFileLinker.assetIndex(of: ov).values
                .contains { $0.lowercased().hasSuffix(".mxf") }
        }
        .map { $0.appendingPathComponent(name) }
        try XCTSkipIf(found == nil, "the reference OV/VF pair is not on this machine")
        let vf = try XCTUnwrap(found)

        let result = try DCPPackageReader.read(packageURL: vf)
        var comps = result.compositions.isEmpty ? [result.composition] : result.compositions
        let missingBefore = DCPVersionFileLinker.missingAssets(in: comps)
        XCTAssertFalse(missingBefore.isEmpty, "this fixture is supposed to be a VF")

        let link = DCPVersionFileLinker.autoLink(&comps, packageRoot: vf)
        XCTAssertNotNil(link.originalVersion, "the OV sits beside it and must be found")
        XCTAssertTrue(link.isComplete,
                      "still missing: \(link.stillMissing.map { "\($0.kind)" }.joined(separator: ", "))")
        for reel in comps.flatMap(\.reels) {
            XCTAssertNotNil(reel.picture?.filePath)
            XCTAssertNotNil(reel.sound?.filePath)
        }
    }
}
