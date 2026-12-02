import XCTest
import AlphaSubCore
@testable import AlphaSubRender

/// The export is named after the CPL, then the codec — the codec as a lab
/// reads it in a file name, not the preset's internal id.
final class ExportFileNameTests: XCTestCase {

    private func preset(_ codec: VideoCodec, dnx: DNxProfile? = nil) -> ExportPreset {
        ExportPreset(id: "internal-slug", name: "x", platform: .professional, container: .mov,
                     video: VideoSettings(codec: codec, dnxProfile: dnx), audio: .pcm24)
    }

    func testTheCodecLabelIsFileSafe() {
        XCTAssertEqual(preset(.proRes422HQ).codecFileLabel, "ProRes422HQ")
        XCTAssertEqual(preset(.h264).codecFileLabel, "H264")
        XCTAssertEqual(preset(.dnxHR, dnx: .dnxhrHQ).codecFileLabel, "DNxHRHQ",
                       "the DNx flavour, since DNxHR alone says nothing about the rate")
    }
}
