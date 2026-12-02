import XCTest
@testable import AlphaSubRender
import AlphaSubCore

final class PresetCatalogTests: XCTestCase {

    func testBuiltInPresetIDsAreUnique() {
        let ids = PresetCatalog.builtIn.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "duplicate preset IDs in catalog")
    }

    func testPresetsRoundTripThroughJSON() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for preset in PresetCatalog.builtIn {
            let data = try encoder.encode(preset)
            let back = try decoder.decode(ExportPreset.self, from: data)
            XCTAssertEqual(back, preset, "preset \(preset.id) did not round-trip")
        }
    }

    func testProResMastersAreNativeEncodable() {
        for preset in PresetCatalog.presets(for: .professional) {
            switch preset.video.codec {
            case .dnxHD, .dnxHR, .proRes4444XQ:
                XCTAssertFalse(preset.isNativeEncodable, "\(preset.id) needs the ffmpeg path")
            default:
                XCTAssertTrue(preset.isNativeEncodable, "\(preset.id) should not need ffmpeg")
            }
        }
    }

    func testPlatformPresetsUseFaststartMP4() {
        for preset in PresetCatalog.builtIn where preset.container == .mp4 {
            XCTAssertTrue(preset.faststart, "\(preset.id): MP4 uploads need faststart")
        }
    }
}
