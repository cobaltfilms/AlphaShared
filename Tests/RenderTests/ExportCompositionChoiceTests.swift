import XCTest
import AlphaSubCore
import AlphaSubDCPRead
@testable import AlphaSubVideoExport

// MARK: - Which CPL a multi-CPL package exports
//
// A DCP can hold several deliverables — a feature and its trailer, or one CPL
// per language. The export took `compositions.first` and never said so, which
// is a guess presented as a result.

final class ExportCompositionChoiceTests: XCTestCase {

    private func composition(_ title: String) -> DCPComposition {
        DCPComposition(uuid: UUID(), standard: .smpte, title: title)
    }

    func testWithOneCompositionNothingChanges() {
        let only = composition("Feature")
        let input = VideoExportInput(dcpComposition: only)
        XCTAssertEqual(input.dcpCompositions.count, 1,
                       "a single-CPL package still presents a list, so the picker and the export read the same collection")
        XCTAssertEqual(input.composition(withUUID: nil)?.uuid, only.uuid)
    }

    func testAnExplicitChoiceIsHonoured() {
        let feature = composition("SampleFilm")
        let trailer = composition("SampleFilm BANDE-ANNONCE")
        let input = VideoExportInput(dcpComposition: feature,
                                     dcpCompositions: [feature, trailer])
        XCTAssertEqual(input.composition(withUUID: trailer.uuid)?.uuid, trailer.uuid)
        XCTAssertEqual(input.composition(withUUID: feature.uuid)?.uuid, feature.uuid)
    }

    /// The default has to stay what every export already did, or opening the
    /// window and pressing Export would silently change which film comes out.
    func testNoChoiceFallsBackToTheFirst() {
        let feature = composition("SampleFilm")
        let trailer = composition("SampleFilm BANDE-ANNONCE")
        let input = VideoExportInput(dcpComposition: feature,
                                     dcpCompositions: [feature, trailer])
        XCTAssertEqual(input.composition(withUUID: nil)?.uuid, feature.uuid)
    }

    /// A choice made against a package that has since been closed or replaced
    /// must not export nothing — nor silently export something the operator
    /// never picked without falling back to the documented default.
    func testAStaleChoiceFallsBackRatherThanFailing() {
        let feature = composition("SampleFilm")
        let input = VideoExportInput(dcpComposition: feature,
                                     dcpCompositions: [feature])
        XCTAssertEqual(input.composition(withUUID: UUID())?.uuid, feature.uuid)
    }

    func testNoDCPAtAllYieldsNoComposition() {
        XCTAssertNil(VideoExportInput().composition(withUUID: nil))
    }
}
