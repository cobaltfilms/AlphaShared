import XCTest
@testable import AlphaSubDCPWrite
@testable import AlphaSubDCPRead
import AlphaSubJ2K

/// Authoring a picture track file end to end: real JPEG2000 codestreams out of
/// the bundled encoder, wrapped into a real 429-4 MXF, read back with the same
/// probe the importer uses.
///
/// The read-back matters more than it looks. A JPEG2000 codestream carries no
/// colour signalling at all, so a track file that says nothing about its
/// colour is a file every downstream tool has to guess about — and guessing
/// is how a DCDM ends up being treated as Rec. 709. The wrap has to write the
/// labels, and nothing but reading the file back proves it did.
final class PictureTrackWriterTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("picwrite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        // The test bundle has no AlphaSubToolBinaries resources, so point the
        // probe at the tool in the repo.
        guard MXFProbe.asdcpInfoOverride == nil else { return }
        let repoTool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        if FileManager.default.isExecutableFile(atPath: repoTool.path) {
            MXFProbe.asdcpInfoOverride = repoTool.path
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Three distinguishable frames of DCI Scope, in a profile small enough to
    /// keep the test honest about time.
    private func encodeFrames(count: Int, profile: DCIProfile) throws -> [URL] {
        let encoder = J2KEncoder(threadCount: 4)
        try XCTSkipUnless(encoder.isAvailable, "grk_compress not available")
        let (w, h) = profile.size
        let plane = w * h
        var urls: [URL] = []
        for frame in 0..<count {
            var samples = [UInt16](repeating: 0, count: plane * 3)
            let level = UInt16(500 + frame * 800)
            for i in 0..<plane {
                samples[i] = UInt16((i % w) * 4095 / max(1, w - 1))
                samples[plane + i] = level
                samples[2 * plane + i] = 2048
            }
            let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
            let url = scratch.appendingPathComponent(String(format: "%08d.j2c", frame))
            try encoder.encode(planar: data, profile: profile, to: url)
            urls.append(url)
        }
        return urls
    }

    func testWrapsCodestreamsIntoAReadablePictureTrackFile() throws {
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps25)
        let frames = try encodeFrames(count: 3, profile: profile)
        let mxf = scratch.appendingPathComponent("picture.mxf")
        let assetUUID = UUID()

        var reported: [Int] = []
        try SMPTEMXFWriter.writePicture(frames: frames,
                                        editRateNum: 25,
                                        assetUUID: assetUUID,
                                        interOpLabels: false,
                                        color: .dcdmXYZ,
                                        to: mxf) { done, total in
            reported.append(done)
            XCTAssertEqual(total, 3)
            return true
        }
        XCTAssertEqual(reported, [1, 2, 3], "every frame reports progress, in order")

        let probe = try MXFProbe.probe(url: mxf)
        XCTAssertEqual(probe.kind, .picture)
        XCTAssertEqual(probe.durationEditUnits, 3)
        XCTAssertEqual(probe.editRateNum, 25)
        XCTAssertEqual(probe.editRateDen, 1)
        XCTAssertEqual(probe.assetUUID, assetUUID)
        XCTAssertFalse(probe.isEncrypted)
        XCTAssertEqual(probe.storedWidth, 2048)
        XCTAssertEqual(probe.storedHeight, 858)
    }

    /// The whole reason `set_picture_color_metadata` exists.
    func testTheWrapWritesDCDMColourLabels() throws {
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let frames = try encodeFrames(count: 1, profile: profile)
        let mxf = scratch.appendingPathComponent("dcdm.mxf")
        try SMPTEMXFWriter.writePicture(frames: frames,
                                        editRateNum: 24,
                                        assetUUID: UUID(),
                                        interOpLabels: false,
                                        color: .dcdmXYZ,
                                        to: mxf) { _, _ in true }

        let probe = try MXFProbe.probe(url: mxf)
        XCTAssertTrue(probe.color.isDCDM,
                      "a package we author must declare X'Y'Z', not leave it to be guessed")
        XCTAssertEqual(probe.color.componentMaxRef, 4095)
        XCTAssertEqual(probe.color.componentMinRef, 0)
    }

    /// A display-referred wrap must NOT come out claiming DCDM — the labels
    /// have to follow the argument, or the option is decoration.
    func testDisplayReferredWrapDeclaresItsOwnColour() throws {
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let frames = try encodeFrames(count: 1, profile: profile)
        let mxf = scratch.appendingPathComponent("rec709.mxf")
        try SMPTEMXFWriter.writePicture(frames: frames,
                                        editRateNum: 24,
                                        assetUUID: UUID(),
                                        interOpLabels: false,
                                        color: .rec709,
                                        to: mxf) { _, _ in true }

        let probe = try MXFProbe.probe(url: mxf)
        XCTAssertFalse(probe.color.isDCDM)
        XCTAssertEqual(probe.color.primaries, "ITU_R_709_2")
    }

    func testCancellingStopsTheWrap() throws {
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let frames = try encodeFrames(count: 3, profile: profile)
        let mxf = scratch.appendingPathComponent("cancelled.mxf")
        XCTAssertThrowsError(
            try SMPTEMXFWriter.writePicture(frames: frames,
                                            editRateNum: 24,
                                            assetUUID: UUID(),
                                            interOpLabels: false,
                                            to: mxf) { done, _ in done < 2 })
    }

    func testAnEmptyFrameListIsRejected() {
        XCTAssertThrowsError(
            try SMPTEMXFWriter.writePicture(frames: [],
                                            editRateNum: 24,
                                            assetUUID: UUID(),
                                            interOpLabels: false,
                                            to: scratch.appendingPathComponent("empty.mxf")) { _, _ in true })
    }
}
