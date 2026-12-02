import XCTest
import SwiftUI
@testable import AlphaSubUI

final class SubtitleStyleTests: XCTestCase {
    func testAppearanceDefaults() {
        let a = SubtitleAppearance()
        XCTAssertEqual(a.fontName, "Helvetica Neue")
        XCTAssertEqual(a.fontSize, 22)
        XCTAssertEqual(a.backgroundOpacity, 0.7, accuracy: 1e-9)
        XCTAssertTrue(a.showBackground); XCTAssertTrue(a.showBorder)
        XCTAssertFalse(a.borderBlur)
    }

    func testAppearanceRoundTrip() throws {
        var a = SubtitleAppearance()
        a.fontSize = 30; a.textColor = .red; a.showBackground = false
        let data = try JSONEncoder().encode(a)
        let b = try JSONDecoder().decode(SubtitleAppearance.self, from: data)
        XCTAssertEqual(a, b)
    }

    func testAppearanceDecodesEmptyJSONToDefaults() throws {
        // The custom init(from:) uses decodeIfPresent throughout — legacy or
        // partial blobs must decode to defaults, never throw.
        let a = try JSONDecoder().decode(SubtitleAppearance.self, from: Data("{}".utf8))
        XCTAssertEqual(a, SubtitleAppearance())
    }

    func testDisplaySettingsRoundTrip() throws {
        var s = SubtitleDisplaySettings()
        s.vPosition = 12; s.lineSpacing = 7
        let data = try JSONEncoder().encode(s)
        let t = try JSONDecoder().decode(SubtitleDisplaySettings.self, from: data)
        XCTAssertEqual(s, t)
    }

    func testDisplaySettingsDecodesLegacyJSONWithoutHPosition() throws {
        // Exactly what's sitting in users' UserDefaults today: no hPosition key.
        let legacy = """
        {"gapFrames":4,"minDurationSeconds":1,"maxDurationSeconds":12,"cplLimit":42,
         "cpsLimit":20,"cplWarning":true,"cpsDisplay":true,"vPosition":10,"lineSpacing":6,
         "deliveryContext":"streaming","contentClass":"adult","useProfileDefaults":true}
        """
        let s = try JSONDecoder().decode(SubtitleDisplaySettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(s.hPosition, 0)          // default applied
        XCTAssertEqual(s.vPosition, 10)         // existing values preserved
    }

    func testHPositionRoundTrip() throws {
        var s = SubtitleDisplaySettings(); s.hPosition = -25
        let t = try JSONDecoder().decode(SubtitleDisplaySettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(t.hPosition, -25)
    }

    func testBorderWidthMigrationFromLegacyDoubles() {
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(nil), 1)     // missing key → default
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(1.0), 1)
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(6.0), 6)
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(99.0), 8)    // clamp high
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(0.0), 0)
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(-3.0), 0)
    }

    func testBorderWidthMigrationKeepsFractions() {
        // #64: DCP XML EffectSize is fractional (1.5 is the norm) — the model
        // stores pixels as Double now, so fractions must survive the round-trip.
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(1.5), 1.5, accuracy: 1e-9)
        XCTAssertEqual(SubtitleAppearance.migrateBorderWidth(2.5), 2.5, accuracy: 1e-9)
    }

    func testAppearanceDecodesLegacyDoubleBorderWidthJSON() throws {
        let legacy = #"{"fontName":"Helvetica Neue","fontSize":22,"borderWidth":2.5}"#
        let a = try JSONDecoder().decode(SubtitleAppearance.self, from: Data(legacy.utf8))
        XCTAssertEqual(a.borderWidth, 2.5, accuracy: 1e-9)
    }

    func testBorderWidthFractionalRoundTrip() throws {
        var a = SubtitleAppearance(); a.borderWidth = 1.5
        let b = try JSONDecoder().decode(SubtitleAppearance.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(b.borderWidth, 1.5, accuracy: 1e-9)
    }

    func testCinemaPresetMatchesDCPExportDefaults() {
        let c = SubtitleAppearance.cinema
        XCTAssertEqual(c.fontSize, 42)
        XCTAssertFalse(c.showBackground)
        XCTAssertTrue(c.showBorder)
        XCTAssertEqual(c.borderWidth, 2)
        XCTAssertFalse(c.borderBlur)
        XCTAssertTrue(c.isCinema)
        // #F2F2F2 in sRGB
        XCTAssertTrue(SubtitleAppearance.colorsClose(c.textColor,
            Color(.sRGB, red: 0xF2/255.0, green: 0xF2/255.0, blue: 0xF2/255.0, opacity: 1)))
    }

    func testIsCinemaTurnsOffWhenEdited() {
        var c = SubtitleAppearance.cinema
        XCTAssertTrue(c.isCinema)
        c.borderWidth = 3
        XCTAssertFalse(c.isCinema)
    }

    func testCinemaPresetSurvivesPersistence() throws {
        let decoded = try JSONDecoder().decode(SubtitleAppearance.self,
                                               from: JSONEncoder().encode(SubtitleAppearance.cinema))
        XCTAssertTrue(decoded.isCinema)   // guards the Data-blob color round-trip
    }

    func testApplyCinemaPositioning() {
        var d = SubtitleDisplaySettings()
        d.vPosition = 20; d.lineSpacing = 10
        d.applyCinemaPositioning()
        XCTAssertEqual(d.vPosition, 8.0)
        XCTAssertEqual(d.lineSpacing, 7.0)
        XCTAssertTrue(d.hasCinemaPositioning)
    }
}

// MARK: - Custom framing guide

/// The preset ratio list was never meant to be exhaustive — a delivery spec
/// can ask for 2.10 or 1.43 — so the guide accepts a ratio of the operator's
/// own. It is stored under a sentinel label rather than as the number itself
/// so a half-typed "2." cannot read as "no guide".
@MainActor
final class CustomRatioGuideTests: XCTestCase {

    private func settings() -> ViewerGuideSettings {
        let suite = UserDefaults(suiteName: "custom-ratio-\(UUID().uuidString)")!
        return ViewerGuideSettings(defaults: suite)
    }

    func testACustomRatioResolvesToAGuide() {
        let s = settings()
        s.customRatio = 2.10
        s.ratioGuideLabel = ViewerRatioGuide.customLabel
        XCTAssertEqual(s.ratioGuide?.ratio ?? 0, 2.10, accuracy: 0.0001)
        XCTAssertEqual(s.ratioGuide?.label, "2.10")
        XCTAssertTrue(s.usesCustomRatio)
    }

    func testTheTypedNumberSurvivesSwitchingToAPresetAndBack() {
        let s = settings()
        s.customRatio = 1.43
        s.ratioGuideLabel = ViewerRatioGuide.customLabel
        s.ratioGuideLabel = "1.85"
        XCTAssertEqual(s.ratioGuide?.ratio ?? 0, 1.85, accuracy: 0.0001)
        s.ratioGuideLabel = ViewerRatioGuide.customLabel
        XCTAssertEqual(s.ratioGuide?.ratio ?? 0, 1.43, accuracy: 0.0001,
                       "switching away and back must not lose what was typed")
    }

    /// The field takes free text, and a zero would divide the picture by zero.
    func testARatioOutsideThePlausibleRangeIsClamped() {
        XCTAssertEqual(ViewerRatioGuide.custom(ratio: 0).ratio, 1.0, accuracy: 0.0001)
        XCTAssertEqual(ViewerRatioGuide.custom(ratio: 99).ratio, 4.0, accuracy: 0.0001)
    }

    func testPresetsStillResolveAndNoneMeansNone() {
        let s = settings()
        XCTAssertNil(s.ratioGuide)
        s.ratioGuideLabel = "2.39"
        XCTAssertEqual(s.ratioGuide?.ratio ?? 0, 2.39, accuracy: 0.0001)
        XCTAssertFalse(s.usesCustomRatio)
    }
}
