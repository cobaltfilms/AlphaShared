import XCTest
import SwiftUI
import AlphaSubCore
@testable import AlphaSubUI

/// The one number that makes burn-in match the projector: a DCP font `Size` is
/// points against the 792-point virtual screen the subtitle specs define
/// (11 inches × 72), not pixels of the output raster.
///
/// Copying it straight through draws the text ~27% too small — the bug issue
/// #63 fixed for the preview. AlphaDCP's export now maps its project style
/// through the same conversion, so these pin that the two entry points, from
/// track metadata and from values, cannot drift apart.
final class DCPFontAttributeAppearanceTests: XCTestCase {

    func testFontSizeIsScaledFromTheVirtualScreenNotCopied() {
        let a = ImportedAppearance.appearance(
            dcp: .init(sizePoints: 42))
        // 42 × 1080/792 ≈ 57.3
        XCTAssertEqual(a.fontSize, 42 * 1080.0 / 792.0, accuracy: 0.001)
        XCTAssertNotEqual(a.fontSize, 42, accuracy: 0.001,
                          "copying the point value through is the bug this exists to prevent")
    }

    /// The reference asset's own values, from the package this was developed
    /// against: Size 40, border, EffectSize 1.5, near-white on black.
    func testTheReferenceAssetsStyleMapsAsExpected() {
        let a = ImportedAppearance.appearance(dcp: .init(
            colorAARRGGBB: "FFF2F2F2",
            sizePoints: 40,
            isBold: false,
            effect: "border",
            effectSize: 1.5,
            effectColorAARRGGBB: "FF000000"))

        XCTAssertEqual(a.fontSize, 40 * 1080.0 / 792.0, accuracy: 0.001)
        XCTAssertTrue(a.showBorder)
        XCTAssertEqual(a.borderWidth, 1.5, accuracy: 0.001,
                       "EffectSize is fractional and must not be rounded to a pixel")
        XCTAssertFalse(a.isBold)
        // A projector composites text straight onto the picture; a background
        // box would be in the reference file and not in the cinema.
        XCTAssertFalse(a.showBackground)
    }

    func testEffectNoneTurnsTheOutlineOff() {
        XCTAssertFalse(ImportedAppearance.appearance(dcp: .init(effect: "none")).showBorder)
        XCTAssertTrue(ImportedAppearance.appearance(dcp: .init(effect: "shadow")).showBorder)
    }

    /// A style that states nothing must leave the caller's settings alone
    /// rather than reset them field by field.
    func testAnEmptyStyleDeclaresNothing() {
        XCTAssertFalse(ImportedAppearance.DCPFontAttributes().declaresAnything)
        XCTAssertTrue(ImportedAppearance.DCPFontAttributes(sizePoints: 40).declaresAnything)
        XCTAssertTrue(ImportedAppearance.DCPFontAttributes(effect: "border").declaresAnything)
    }

    /// Both entry points are the same conversion. If the metadata path and the
    /// value path ever disagree, the preview and the burn-in disagree — which
    /// is only discovered on a screen.
    func testMetadataAndValuePathsAgree() {
        var track = Track(name: "t", subtitles: [])
        track.metadata = [
            "dcp_font_color": "FFF2F2F2",
            "dcp_font_size": "40",
            "dcp_font_weight": "bold",
            "dcp_font_effect": "border",
            "dcp_font_effectSize": "1.5",
            "dcp_font_effectColor": "FF000000",
        ]
        let fromMetadata = ImportedAppearance.appearance(for: track)
        let fromValues = ImportedAppearance.appearance(dcp: .init(
            colorAARRGGBB: "FFF2F2F2", sizePoints: 40, isBold: true,
            effect: "border", effectSize: 1.5, effectColorAARRGGBB: "FF000000"))

        XCTAssertEqual(fromMetadata?.fontSize, fromValues.fontSize)
        XCTAssertEqual(fromMetadata?.isBold, fromValues.isBold)
        XCTAssertEqual(fromMetadata?.showBorder, fromValues.showBorder)
        XCTAssertEqual(fromMetadata?.borderWidth, fromValues.borderWidth)
        XCTAssertEqual(fromMetadata?.textColor, fromValues.textColor)
        XCTAssertEqual(fromMetadata?.borderColor, fromValues.borderColor)
    }

    /// DCP colour is AARRGGBB — alpha FIRST. Reading it as RRGGBBAA turns
    /// opaque white into transparent something-else, which is invisible in a
    /// unit test and glaring on a screen.
    func testColourIsReadAlphaFirst() {
        let a = ImportedAppearance.appearance(dcp: .init(colorAARRGGBB: "FFFF0000"))
        XCTAssertEqual(a.textColor, Color(nsColor: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)))
    }
}
