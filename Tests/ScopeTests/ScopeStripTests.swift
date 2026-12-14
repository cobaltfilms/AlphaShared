import XCTest
import SwiftUI
import AppKit
@testable import AlphaSubScopes

/// The strip as it is put on screen: its colours, its controls and how its
/// instruments share the height.
@MainActor
final class ScopeStripTests: XCTestCase {

    /// Black, not the near-black it was: a faint lit cell must never be
    /// darker than the panel it sits on.
    func testTheInstrumentsSitOnBlack() throws {
        let colour = try XCTUnwrap(NSColor(ScopePalette.background).usingColorSpace(.sRGB))
        XCTAssertEqual(colour.redComponent, 0, accuracy: 0.001)
        XCTAssertEqual(colour.greenComponent, 0, accuracy: 0.001)
        XCTAssertEqual(colour.blueComponent, 0, accuracy: 0.001)
        XCTAssertEqual(colour.alphaComponent, 1, accuracy: 0.001)
    }

    /// One box for every button, a plate exactly around it, and a title row
    /// as tall as the plate so the plate never sits on an instrument.
    func testTheControlsShareOneSizeAndTheirRowHoldsThem() {
        XCTAssertEqual(ScopeControls.plateHeight, ScopeControls.buttonSide + ScopeControls.platePadding * 2)
        XCTAssertGreaterThanOrEqual(ScopeControls.buttonSide, 20, "a 20 pt target at least")
        XCTAssertGreaterThan(ScopeControls.gapToInstrument, 4, "more room than the 4 pt it had")
        XCTAssertGreaterThan(ScopeControls.gapToTitle, 4)
    }

    /// The vectorscope panel is exactly its square and the title row above
    /// it, whatever height the strip is given: the docked strip and a taller
    /// torn-off window alike, with no gap beside the square.
    func testTheVectorscopePanelFitsItsSquareAtAnyHeight() {
        let titleRow = ScopeControls.plateHeight + ScopeControls.gapToInstrument
        for height: CGFloat in [164, 200, 244, 400] {
            let width = VideoScopesView<EmptyView>.vectorscopePanelRatio(height: height) * height
            XCTAssertEqual(width, height - titleRow, accuracy: 0.001, "at \(height) pt")
        }
        XCTAssertEqual(VideoScopesView<EmptyView>.vectorscopePanelRatio(height: 0), 1, "not measured yet")
    }
}
