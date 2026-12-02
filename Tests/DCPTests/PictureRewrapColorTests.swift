import XCTest
import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Rewrapping a picture track used to lose its colour signalling.
///
/// `JP2K::PictureDescriptor` — the only thing asdcplib hands from reader to
/// writer — carries geometry, coding style and profile, but no
/// ColorPrimaries, TransferCharacteristic or CodingEquations. So the writer
/// rebuilt the output descriptor without them, and a rewrapped package came
/// out declaring nothing where the source declared SMPTE ST 428-1. Measured
/// on a real 2K reel: the source had all three ULs, the rewrapped copy had
/// none. The bridge now copies them across, and this test is what keeps them
/// there.
final class PictureRewrapColorTests: XCTestCase {

    /// A picture MXF small enough to rewrap inside a test run.
    private var samplePicture: URL? {
        let candidates = [
            PrivateFixtures.fixture("reels-picture-b.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The test bundle has no AlphaSubToolBinaries resources, so point the
    /// probe at the tool in the repo.
    override func setUp() {
        super.setUp()
        guard MXFProbe.asdcpInfoOverride == nil else { return }
        let repoTool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        if FileManager.default.isExecutableFile(atPath: repoTool.path) {
            MXFProbe.asdcpInfoOverride = repoTool.path
        }
    }

    func testRewrapPreservesColorSignalling() throws {
        guard let source = samplePicture else { throw XCTSkip("No sample picture MXF.") }
        guard let probed = try? MXFProbe.probe(url: source) else {
            throw XCTSkip("asdcp-info unavailable.")
        }

        let sourceColor = probed.color
        XCTAssertEqual(sourceColor.primaries, "SMPTE_428_1",
                       "the fixture is meant to be a DCDM-signalled picture")
        XCTAssertEqual(sourceColor.transferCharacteristic, "SMPTE_428_1")
        XCTAssertTrue(sourceColor.isDCDM)

        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-rewrap-\(UUID().uuidString).mxf")
        defer { try? FileManager.default.removeItem(at: output) }

        _ = try SMPTEMXFWriter.rewrap(source: source, to: output,
                                      newAssetUUID: UUID(),
                                      interOpLabels: false) { _, _ in true }

        // Confirm real essence was written before trusting the colour fields.
        let rewrappedProbe = try MXFProbe.probe(url: output)
        XCTAssertEqual(rewrappedProbe.durationEditUnits, probed.durationEditUnits,
                       "rewrap did not reproduce the source's frames")
        let sourceSize = try FileManager.default
            .attributesOfItem(atPath: source.path)[.size] as? Int ?? 0
        let outputSize = try FileManager.default
            .attributesOfItem(atPath: output.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(outputSize, sourceSize / 2, "rewrapped file is implausibly small")

        let rewrapped = rewrappedProbe.color
        XCTAssertEqual(rewrapped.primaries, sourceColor.primaries,
                       "rewrap dropped ColorPrimaries")
        XCTAssertEqual(rewrapped.transferCharacteristic, sourceColor.transferCharacteristic,
                       "rewrap dropped TransferCharacteristic")
        XCTAssertEqual(rewrapped.codingEquations, sourceColor.codingEquations,
                       "rewrap dropped CodingEquations")
        XCTAssertEqual(rewrapped.componentMaxRef, sourceColor.componentMaxRef)
        XCTAssertEqual(rewrapped.componentMinRef, sourceColor.componentMinRef)
        XCTAssertEqual(rewrapped.isFullRange(bitDepth: 12), true)
    }
}
