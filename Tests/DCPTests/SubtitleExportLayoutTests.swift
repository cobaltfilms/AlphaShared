import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPWrite

// MARK: - The DLP export layout reaches the writer
//
// `Request.SubtitleLayout` carries the export dialog's DLP Layout block —
// position, line height, direction, schema — down to the subtitle exporters.
// Two things must hold, and only one of them is obvious:
//
//   1. a value the dialog set is applied, and
//   2. a value it did NOT set leaves the exporter's options untouched, so the
//      track's own `dcp_*` metadata still decides.
//
// (2) is the one worth a test. Every package written before this control
// existed relied on track metadata alone, and a layout that helpfully
// substituted its own defaults for absent fields would silently restyle
// somebody else's imported DCP.
//
// The third rule is structural: the writer sets the asset identifiers
// (resource id, font URN, reel number) *after* the layout, so a stray key in
// the layout cannot overwrite them. An XML whose Id disagrees with its CPL is
// unplayable, not merely mislaid.

final class SubtitleExportLayoutTests: XCTestCase {

    private typealias Layout = DCPPackageWriter.Request.SubtitleLayout

    // MARK: What it sets

    func testSetValuesAreApplied() {
        var options = ExportOptions()
        Layout(vPosition: 8, lineHeight: 6,
               extra: ["dcp_text_direction": "rtl"]).apply(to: &options)

        XCTAssertEqual(options.vPosition, 8)
        XCTAssertEqual(options.lineHeight, 6)
        XCTAssertEqual(options.extra["dcp_text_direction"], "rtl")
    }

    func testExtraKeysAccumulateRatherThanReplaceTheDictionary() {
        var options = ExportOptions()
        options.extra["dcp_reel_number"] = "3"
        Layout(extra: ["dcp_text_direction": "rtl"]).apply(to: &options)

        XCTAssertEqual(options.extra["dcp_reel_number"], "3",
                       "applying a layout must not wipe options the writer already set")
        XCTAssertEqual(options.extra["dcp_text_direction"], "rtl")
    }

    // MARK: What it leaves alone

    func testAnEmptyLayoutChangesNothing() {
        var options = ExportOptions()
        options.vPosition = 12
        options.lineHeight = 9
        options.extra["dcp_font_urn"] = "urn:uuid:kept"

        Layout().apply(to: &options)

        XCTAssertEqual(options.vPosition, 12)
        XCTAssertEqual(options.lineHeight, 9)
        XCTAssertEqual(options.extra["dcp_font_urn"], "urn:uuid:kept")
    }

    /// The half-set case: a dialog that filled in the position but not the
    /// line height must not reset the line height.
    func testAnUnsetFieldDoesNotClearAnExistingValue() {
        var options = ExportOptions()
        options.lineHeight = 9
        Layout(vPosition: 8).apply(to: &options)

        XCTAssertEqual(options.vPosition, 8)
        XCTAssertEqual(options.lineHeight, 9,
                       "an unset layout field must leave the exporter's value in place")
    }

    /// Nil must mean "absent", not "zero" — 0 is a legal position (the very
    /// bottom edge) and the two cannot be allowed to collapse.
    func testZeroIsAValueAndNotAnAbsence() {
        var options = ExportOptions()
        options.vPosition = 12
        Layout(vPosition: 0).apply(to: &options)

        XCTAssertEqual(options.vPosition, 0,
                       "0% is the bottom edge, a real choice — not the same as unset")
    }

    // MARK: The default on Request

    func testARequestWithoutALayoutCarriesAnEmptyOne() {
        let request = DCPPackageWriter.Request(
            packageName: "P",
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24)

        XCTAssertNil(request.subtitleLayout.vPosition)
        XCTAssertNil(request.subtitleLayout.lineHeight)
        XCTAssertTrue(request.subtitleLayout.extra.isEmpty,
                      "an export that never opened the dialog must be byte-identical "
                        + "to one written before the dialog existed")
    }
}
