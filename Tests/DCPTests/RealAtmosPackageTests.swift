import XCTest
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// The ASC StEM2 SMPTE package — reference material, not something we made —
/// carrying a real Dolby Atmos track alongside a 16-channel PCM bed.
///
/// Everything asserted here was read off the package first and written down
/// second. That is the point: the Atmos path had no real file to answer to
/// until this one, and a probe that agrees with itself proves nothing.
///
///     ALPHASUB_ATMOS_DCP=/path/to/package swift test --filter RealAtmosPackage
final class RealAtmosPackageTests: XCTestCase {

    private static let defaultPath =
        PrivateFixtures.fixture("788782_StEM-2_TST-1-48nit-14fl_S_EN-XX_OV_71-IAB_4K_ASC_20220608_DLX_SMPTE_OV").path

    private func packageURL() throws -> URL {
        let path = ProcessInfo.processInfo.environment["ALPHASUB_ATMOS_DCP"] ?? Self.defaultPath
        try XCTSkipIf(!FileManager.default.fileExists(atPath: path),
                      "ASC StEM2 Atmos package not present on this machine")
        return URL(fileURLWithPath: path)
    }

    private func track(_ package: URL, containing fragment: String) throws -> URL {
        let files = try FileManager.default.contentsOfDirectory(at: package,
                                                                includingPropertiesForKeys: nil)
        guard let match = files.first(where: {
            $0.pathExtension.lowercased() == "mxf" && $0.lastPathComponent.contains(fragment)
        }) else { throw XCTSkip("no track file matching \(fragment)") }
        return match
    }

    private var scratch: URL!

    override func setUpWithError() throws {
        // The probe is bridge-level, but MXFProbe checks the rewrapped file's
        // asset id and the test bundle has no AlphaSubToolBinaries resources.
        if MXFProbe.asdcpInfoOverride == nil {
            let repoTool = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
            if FileManager.default.isExecutableFile(atPath: repoTool.path) {
                MXFProbe.asdcpInfoOverride = repoTool.path
            }
        }
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("atmos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: Classifying

    /// Three track files, three answers. The one that matters is the last: the
    /// PCM bed and the Atmos track are both "sound" to a human reading the
    /// package, and treating the Atmos track as PCM is what the essence-kind
    /// question exists to prevent.
    func testItTellsTheThreeTrackFilesApart() throws {
        let package = try packageURL()

        let picture = try track(package, containing: "_pic")
        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: picture), .picture)

        // The filename says "71-IAB". The ESSENCE is 16-channel PCM — which is
        // exactly why the name is not what gets asked.
        let bed = try track(package, containing: "IAB-R1")
        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: bed), .sound)
        XCTAssertNil(DCPImmersiveAudio.kind(of: bed))

        let atmos = try track(package, containing: "Mission_SHR")
        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: atmos), .dolbyAtmos)
        XCTAssertEqual(DCPImmersiveAudio.kind(of: atmos), .dolbyAtmos)
    }

    // MARK: Reading the Atmos track

    /// Values read off the package, not derived from our own writer.
    func testItReadsWhatTheAtmosTrackDeclares() throws {
        let package = try packageURL()
        let info = try DCPImmersiveAudio.probeAtmos(at: try track(package, containing: "Mission_SHR"))

        XCTAssertEqual(info.editRateNum, 24)
        XCTAssertEqual(info.editRateDen, 1)
        XCTAssertEqual(info.durationFrames, 25115)
        XCTAssertEqual(info.maximumChannelCount, 10)
        XCTAssertEqual(info.maximumObjectCount, 118)
        XCTAssertEqual(info.firstFrame, 0)
        XCTAssertEqual(info.coderVersion, 1)
        XCTAssertEqual(info.projectID, "7b925ca6-9f01-43bd-ad65-91aac1a3d798")
        XCTAssertFalse(info.isEncrypted)
        XCTAssertEqual(info.durationSeconds, 25115.0 / 24.0, accuracy: 0.001)
    }

    /// The immersive track is one frame LONGER than the PCM bed (25115 against
    /// 25114) in this package, which is normal and is why the reel check only
    /// complains about a track that runs SHORT.
    func testTheImmersiveTrackMayOutrunTheBed() throws {
        let package = try packageURL()
        let info = try DCPImmersiveAudio.probeAtmos(at: try track(package, containing: "Mission_SHR"))
        XCTAssertTrue(DCPImmersiveAudio.mismatches(atmos: info,
                                                   reelDurationFrames: 25114,
                                                   compositionEditRate: 24).isEmpty)
        XCTAssertFalse(DCPImmersiveAudio.mismatches(atmos: info,
                                                    reelDurationFrames: 30000,
                                                    compositionEditRate: 24).isEmpty)
    }

    // MARK: Carrying it through a rewrap

    /// The whole reason the Atmos rewrap exists. Every field the CPL mirrors
    /// has to come out the far side unchanged; a rewrap that rebuilt the
    /// descriptor from defaults would produce a track file quietly
    /// disagreeing with the composition referencing it.
    func testARewrapKeepsEveryFieldTheCPLMirrors() throws {
        let package = try packageURL()
        let source = try track(package, containing: "Mission_SHR")
        let before = try DCPImmersiveAudio.probeAtmos(at: source)

        let output = scratch.appendingPathComponent("rewrapped-atmos.mxf")
        let newID = UUID()
        var lastReported = 0
        try SMPTEMXFWriter.rewrap(source: source, to: output,
                                  newAssetUUID: newID,
                                  interOpLabels: false) { done, total in
            XCTAssertEqual(total, before.durationFrames)
            lastReported = done
            return true
        }
        XCTAssertEqual(lastReported, before.durationFrames, "every frame reported")

        let after = try DCPImmersiveAudio.probeAtmos(at: output)
        XCTAssertEqual(after.maximumChannelCount, before.maximumChannelCount)
        XCTAssertEqual(after.maximumObjectCount, before.maximumObjectCount)
        XCTAssertEqual(after.coderVersion, before.coderVersion)
        XCTAssertEqual(after.firstFrame, before.firstFrame)
        XCTAssertEqual(after.projectID, before.projectID,
                       "the Atmos project ID says two packages carry the same mix")
        XCTAssertEqual(after.durationFrames, before.durationFrames)
        XCTAssertEqual(after.editRateNum, before.editRateNum)

        // The ESSENCE has to be there too. A descriptor that round-trips over
        // an empty file would pass every assertion above: 25115 frames of a
        // few hundred bytes each is not a copy of an 821 MB track.
        let sourceBytes = (try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.intValue ?? 0
        let outputBytes = (try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(outputBytes, Int(Double(sourceBytes) * 0.98),
                             "rewrapped \(outputBytes) bytes from a \(sourceBytes)-byte source")

        // Still Atmos, and now under the asset id we asked for.
        XCTAssertEqual(DCPImmersiveAudio.essenceKind(of: output), .dolbyAtmos)
        let probe = try MXFProbe.probe(url: output)
        XCTAssertEqual(probe.assetUUID, newID)
    }

    func testARewrapCanBeCancelled() throws {
        let package = try packageURL()
        let source = try track(package, containing: "Mission_SHR")
        let output = scratch.appendingPathComponent("cancelled-atmos.mxf")
        XCTAssertThrowsError(
            try SMPTEMXFWriter.rewrap(source: source, to: output,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false) { done, _ in done < 10 })
    }
}
