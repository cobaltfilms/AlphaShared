import XCTest
@testable import AlphaSubUI
import AlphaSubCore

/// Issue #63 — a DCP XML `Font Size` is in points against an 11-inch screen
/// (792 pt, per TI CineCanvas / SMPTE ST 428-7), not pixels on the viewer's
/// 1080-line reference frame. Mapping the raw value 1:1 rendered imported
/// subtitles ~27% too small (42 pt shown where ~57 px was truthful).
final class ImportedAppearanceTests: XCTestCase {

    func testViewerFontSizeConversion() {
        // 792 pt = the full screen height = the full 1080-line reference.
        XCTAssertEqual(ImportedAppearance.viewerFontSize(dcpPoints: 792), 1080, accuracy: 1e-9)
        // The DCP default: 42 pt → 42 × 1080/792 ≈ 57.27 px on the reference.
        XCTAssertEqual(ImportedAppearance.viewerFontSize(dcpPoints: 42),
                       42.0 * 1080.0 / 792.0, accuracy: 1e-9)
    }

    func testAppearanceConvertsDCPFontSize() {
        var track = Track()
        track.metadata["dcp_font_size"] = "42"
        let appearance = ImportedAppearance.appearance(for: track)
        XCTAssertNotNil(appearance)
        XCTAssertEqual(appearance!.fontSize, 42.0 * 1080.0 / 792.0, accuracy: 1e-9)
    }

    func testAppearanceKeepsBaseSizeForInvalidDCPSize() {
        for bad in ["0", "-3", "abc"] {
            var track = Track()
            track.metadata["dcp_font_size"] = bad
            track.metadata["dcp_font_color"] = "FFFFFFFF"   // another key, so the track still qualifies
            let appearance = ImportedAppearance.appearance(for: track)
            XCTAssertEqual(appearance?.fontSize, SubtitleAppearance().fontSize,
                           "size \(bad) must leave the base size untouched")
        }
    }

    func testAppearanceIsNilWithoutDCPMetadata() {
        XCTAssertNil(ImportedAppearance.appearance(for: Track()))
    }

    func testAppearanceKeepsFractionalEffectSize() {
        // #64: DCP EffectSize is fractional (1.5 is the norm); the viewer's
        // border width is a Double, so the fraction must survive.
        var track = Track()
        track.metadata["dcp_font_effect"] = "border"
        track.metadata["dcp_font_effectSize"] = "1.5"
        let appearance = ImportedAppearance.appearance(for: track)
        XCTAssertEqual(appearance?.borderWidth ?? 0, 1.5, accuracy: 1e-9)
    }

    func testDeclaredFontFamilyMatchesInstalledFamily() {
        // #59: a DCP references its font by Id / file URI; adopt the name when
        // it matches an installed family. "Helvetica" ships with macOS.
        XCTAssertEqual(ImportedAppearance.declaredFontFamily(metadata: ["dcp_font_id": "Helvetica"]),
                       "Helvetica")
        XCTAssertEqual(ImportedAppearance.declaredFontFamily(metadata: ["dcp_font_uri": "Helvetica.ttf"]),
                       "Helvetica")
        // Opaque ids and uninstalled fonts leave the user's font untouched.
        XCTAssertNil(ImportedAppearance.declaredFontFamily(metadata: ["dcp_font_id": "FontID"]))
        XCTAssertNil(ImportedAppearance.declaredFontFamily(metadata: [:]))
    }

    func testAppearanceAdoptsDeclaredFontFamily() {
        var track = Track()
        track.metadata["dcp_font_size"] = "42"   // so the track qualifies
        track.metadata["dcp_font_id"] = "Helvetica"
        XCTAssertEqual(ImportedAppearance.appearance(for: track)?.fontName, "Helvetica")
    }
}
