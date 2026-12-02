import XCTest
import SwiftUI
import AppKit
@testable import AlphaSubScopes

/// The parts of the scope panel that are geometry or arithmetic rather than
/// taste: where the vectorscope's marks go, what the peak readout says and how
/// wide it is, and when the strip admits to hiding an instrument. Each was a
/// defect someone found by looking; none of them needs looking at again.
@MainActor
final class ScopeDisplayTests: XCTestCase {

    // MARK: Vectorscope graticule

    private func rect(of target: VectorscopeGraticule.Target) -> CGRect {
        let extent = VectorscopeGraticule.labelHalfSize(target.name)
        return CGRect(x: target.label.x - extent.width, y: target.label.y - extent.height,
                      width: extent.width * 2, height: extent.height * 2)
    }

    private func square(at p: CGPoint, half: CGFloat) -> CGRect {
        CGRect(x: p.x - half, y: p.y - half, width: half * 2, height: half * 2)
    }

    /// The name of a colour used to sit where its 100 % cross is drawn, and at
    /// ×2 "Yl" and "B" sat on the horizontal axis. At every panel size, from
    /// the smallest the strip allows to a torn-off window, and at both zooms.
    func testNoNameTouchesACrossABoxAnAxisOrAnotherName() {
        for zoom in [1.0, 2.0] {
            for side in stride(from: 120.0, through: 420.0, by: 5.0) {
                let size = CGSize(width: side, height: side)
                let layout = VectorscopeGraticule(size: size, zoom: zoom)
                XCTAssertEqual(layout.targets.map(\.name), ["R", "Yl", "G", "Cy", "B", "Mg"])
                let context = "side \(side) zoom \(zoom)"
                for target in layout.targets {
                    let name = rect(of: target)
                    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(name),
                                  "\(target.name) leaves the panel, \(context)")
                    XCTAssertFalse(name.minX < layout.centre.x && name.maxX > layout.centre.x,
                                   "\(target.name) is on the vertical axis, \(context)")
                    XCTAssertFalse(name.minY < layout.centre.y && name.maxY > layout.centre.y,
                                   "\(target.name) is on the horizontal axis, \(context)")
                    for other in layout.targets {
                        if let cross = other.cross {
                            XCTAssertFalse(name.intersects(square(at: cross, half: VectorscopeGraticule.crossHalf)),
                                           "\(target.name) is on the 100% cross of \(other.name), \(context)")
                        }
                        if let box = other.box {
                            XCTAssertFalse(name.intersects(square(at: box, half: VectorscopeGraticule.boxHalf)),
                                           "\(target.name) is on the 75% box of \(other.name), \(context)")
                        }
                        if other.name != target.name {
                            XCTAssertFalse(name.intersects(rect(of: other)),
                                           "\(target.name) is on \(other.name), \(context)")
                        }
                    }
                    // The skin line runs between red and yellow.
                    for step in 0...100 {
                        let t = CGFloat(step) / 100
                        let p = CGPoint(x: layout.centre.x + (layout.skinEnd.x - layout.centre.x) * t,
                                        y: layout.centre.y + (layout.skinEnd.y - layout.centre.y) * t)
                        XCTAssertFalse(name.contains(p), "\(target.name) is on the skin line, \(context)")
                    }
                }
            }
        }
    }

    /// A name that has moved off its cross must still be the name of ITS box.
    func testANameStaysBesideItsOwnBox() {
        for side in stride(from: 120.0, through: 420.0, by: 5.0) {
            let layout = VectorscopeGraticule(size: CGSize(width: side, height: side), zoom: 1)
            for target in layout.targets {
                guard let box = target.box else {
                    XCTFail("\(target.name) has no box at ×1, side \(side)")
                    continue
                }
                let own = hypot(target.label.x - box.x, target.label.y - box.y)
                XCTAssertLessThan(own, 22, "\(target.name) has drifted from its box, side \(side)")
                for other in layout.targets where other.name != target.name {
                    guard let theirs = other.box else { continue }
                    XCTAssertLessThan(own, hypot(target.label.x - theirs.x, target.label.y - theirs.y),
                                      "\(target.name) is nearer the box of \(other.name), side \(side)")
                }
            }
        }
    }

    /// At ×1 every reference is on the panel; at ×2 the boxes and the 100 %
    /// crosses are off it, and the names stay at the edge in their direction.
    func testZoomTwoKeepsTheNamesAndDropsWhatIsOffThePanel() {
        let size = CGSize(width: 145, height: 145)
        let plain = VectorscopeGraticule(size: size, zoom: 1)
        XCTAssertTrue(plain.targets.allSatisfy { $0.box != nil && $0.cross != nil })
        XCTAssertEqual(plain.rings.map(\.fraction), [0.25, 0.5, 0.75, 1.0])

        let zoomed = VectorscopeGraticule(size: size, zoom: 2)
        XCTAssertTrue(zoomed.targets.allSatisfy { $0.box == nil && $0.cross == nil })
        XCTAssertEqual(zoomed.rings.compactMap { $0.label == nil ? nil : $0.fraction }, [0.25, 0.5])
        for (a, b) in zip(plain.targets, zoomed.targets) {
            // Same side of the centre as its box at ×1, and within a few
            // degrees of that direction.
            let boxAngle = atan2(a.box!.y - plain.centre.y, a.box!.x - plain.centre.x)
            let nameAngle = atan2(b.label.y - zoomed.centre.y, b.label.x - zoomed.centre.x)
            var difference = abs(boxAngle - nameAngle)
            if difference > .pi { difference = 2 * .pi - difference }
            XCTAssertLessThan(difference, 25 * .pi / 180, "\(b.name) no longer points at its hue")
            XCTAssertEqual(hypot(b.label.x - zoomed.centre.x, b.label.y - zoomed.centre.y),
                           zoomed.half - 9, accuracy: 0.01)
        }
    }

    // MARK: Peak readout

    func testTheReadoutPrintsWholePercentInsideTheScale() {
        XCTAssertEqual(ScopePeakReadout.text(for: 0), "0")
        XCTAssertEqual(ScopePeakReadout.text(for: 0.5), "50")
        XCTAssertEqual(ScopePeakReadout.text(for: 1), "100")
        XCTAssertEqual(ScopePeakReadout.text(for: 1.7), "100")
        XCTAssertEqual(ScopePeakReadout.text(for: -0.2), "0")
        XCTAssertTrue(ScopePeakReadout.isClipped(1))
        XCTAssertFalse(ScopePeakReadout.isClipped(0.99))
    }

    private func fittingSize<V: View>(_ view: V) -> CGSize {
        NSHostingView(rootView: view).fittingSize
    }

    /// The readout is in a title row. A figure going from one digit to three
    /// must not make it — and so the panel under it — any wider.
    func testTheReadoutIsTheSameWidthWhateverItShows() {
        for mode in ScopeWaveform.Mode.allCases {
            let low = fittingSize(ScopePeakReadout(mode: mode, peak: (0, 0.07, 0), peakLuma: 0.01))
            let mid = fittingSize(ScopePeakReadout(mode: mode, peak: (0.93, 0.5, 0.11), peakLuma: 0.47))
            let high = fittingSize(ScopePeakReadout(mode: mode, peak: (1, 1, 1), peakLuma: 1))
            XCTAssertGreaterThan(high.width, 10)
            XCTAssertEqual(low.width, high.width, accuracy: 0.01, "\(mode)")
            XCTAssertEqual(mid.width, high.width, accuracy: 0.01, "\(mode)")
            XCTAssertEqual(low.height, high.height, accuracy: 0.01, "\(mode)")
        }
    }

    /// One figure for the one trace of a luma waveform; three for the others.
    func testTheLumaReadoutIsNarrowerThanTheThreeChannels() {
        let luma = fittingSize(ScopePeakReadout(mode: .luma, peak: (1, 1, 1), peakLuma: 1))
        let parade = fittingSize(ScopePeakReadout(mode: .parade, peak: (1, 1, 1), peakLuma: 1))
        XCTAssertLessThan(luma.width, parade.width / 2)
    }

    /// The vectorscope panel was as wide as its raster once it had a trace and
    /// as wide as its minimum without one.
    func testTheVectorscopeIsTheSameSizeWithAndWithoutATrace() throws {
        let raster = ScopeRaster(width: 384, height: 384)
        let image = try XCTUnwrap(ScopeImage.image(rasters: [raster], tints: [ScopeImage.lumaTint],
                                                   sideBySide: false))
        let empty = fittingSize(VectorscopeDisplay(image: nil))
        let traced = fittingSize(VectorscopeDisplay(image: image))
        XCTAssertEqual(empty.width, traced.width, accuracy: 0.01)
        XCTAssertEqual(empty.height, traced.height, accuracy: 0.01)
    }

    // MARK: Scrolling

    func testTheStripSaysWhichEdgesHideSomething() {
        // Fits: nothing hidden, and rounding does not count.
        XCTAssertEqual(ScopeOverflow.hidden(content: CGRect(x: 0, y: 0, width: 500, height: 160), viewport: 500),
                       .init(leading: false, trailing: false))
        XCTAssertEqual(ScopeOverflow.hidden(content: CGRect(x: 0, y: 0, width: 500.6, height: 160), viewport: 500),
                       .init(leading: false, trailing: false))
        // Wider than the pane, at rest: more to the right.
        XCTAssertEqual(ScopeOverflow.hidden(content: CGRect(x: 0, y: 0, width: 700, height: 160), viewport: 500),
                       .init(leading: false, trailing: true))
        // Scrolled part of the way: more on both sides.
        XCTAssertEqual(ScopeOverflow.hidden(content: CGRect(x: -80, y: 0, width: 700, height: 160), viewport: 500),
                       .init(leading: true, trailing: true))
        // Scrolled to the end: more to the left only.
        XCTAssertEqual(ScopeOverflow.hidden(content: CGRect(x: -200, y: 0, width: 700, height: 160), viewport: 500),
                       .init(leading: true, trailing: false))
    }
}
