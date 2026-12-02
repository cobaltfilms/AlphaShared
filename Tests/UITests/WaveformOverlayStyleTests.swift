import XCTest
import AppKit
import AlphaSubCore
import AlphaSubWaveform
@testable import AlphaSubUI

/// The overlay's selection colours are a public style (green by default, an
/// app's accent when it passes one), and the static layer is rebuilt when a
/// marker's colour, name or position changes.
@MainActor
final class WaveformOverlayStyleTests: XCTestCase {

    private func view(markers: [TimelineMarker] = [], selected: Bool = false,
                      style: WaveformOverlayStyle = .standard) -> (WaveformDrawingView, Subtitle) {
        let cue = Subtitle(startTime: Timecode(totalFrames: 25, frameRate: .fps25),
                           endTime: Timecode(totalFrames: 175, frameRate: .fps25),
                           textBlocks: [TextBlock(plainText: "Cue")])
        let v = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        v.subtitles = [cue]
        v.selectedIDs = selected ? [cue.id] : []
        v.totalDuration = 10
        v.visibleStart = 0
        v.visibleDuration = 10
        v.timelineMarkers = markers
        v.style = style
        return (v, cue)
    }

    /// RGBA of the pixel at (x, y) points from the top-left, drawn at 1x.
    private func pixel(of v: WaveformDrawingView, x: Int, yFromTop: Int) -> (r: Int, g: Int, b: Int) {
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        let scale = rep.pixelsWide / Int(v.bounds.width)
        let c = rep.colorAt(x: x * scale, y: yFromTop * scale)!.usingColorSpace(.sRGB)!
        return (Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }

    func testTheDefaultStyleIsTodaysGreen() {
        let overlay = WaveformOverlay(renderer: WaveformRenderer(), currentTime: 0, totalDuration: 10,
                                      visibleStart: 0, visibleDuration: 10)
        XCTAssertEqual(overlay.style, WaveformOverlayStyle.standard, "a caller passing no style is unchanged")
        XCTAssertEqual(WaveformOverlayStyle.standard.selectedRegion.components?.map { Double($0) } ?? [],
                       [0.12, 0.90, 0.50, 0.16].map { Double(CGFloat($0)) })
    }

    func testTheSelectedBarIsDrawnInTheStylesColour() {
        let gold = WaveformOverlayStyle.accent(red: 0.965, green: 0.757, blue: 0.314)
        // The bar sits 3 pt above the bottom, 24 pt high: sample its middle.
        let (green, _) = view(selected: true)
        let (golden, _) = view(selected: true, style: gold)
        let g = pixel(of: green, x: 100, yFromTop: 120 - 8)
        let y = pixel(of: golden, x: 100, yFromTop: 120 - 8)
        XCTAssertGreaterThan(g.g, g.r, "standard: green bar \(g)")
        XCTAssertGreaterThan(y.r, y.b + 80, "gold bar \(y)")
        XCTAssertGreaterThan(y.r, y.g, "gold bar \(y)")
    }

    func testAMarkersColourNameOrPlaceChangesTheStaticSignature() {
        var marker = TimelineMarker(time: 2, name: "A", color: "Blue")
        let (v, _) = view(markers: [marker])
        let blue = v.computeStaticSignature()
        marker.color = "Red"
        v.timelineMarkers = [marker]
        let red = v.computeStaticSignature()
        XCTAssertNotEqual(blue, red, "a recoloured marker must repaint")
        marker.name = "B"
        v.timelineMarkers = [marker]
        XCTAssertNotEqual(red, v.computeStaticSignature(), "a renamed marker must repaint")
        let named = v.computeStaticSignature()
        marker.time = 3
        v.timelineMarkers = [marker]
        XCTAssertNotEqual(named, v.computeStaticSignature(), "a moved marker must repaint")
    }

    func testARecolouredMarkerIsDrawnInItsNewColour() {
        // Through the same path SwiftUI takes: signature, cache, draw.
        var marker = TimelineMarker(time: 5, name: "", color: "Blue")
        let (v, _) = view(markers: [marker])
        func headPixel() -> (r: Int, g: Int, b: Int) {
            v.invalidateStaticCacheIfInputsChanged()
            // The pennant: just right of the stem at x = 200, near the top.
            return pixel(of: v, x: 203, yFromTop: 3)
        }
        let before = headPixel()
        XCTAssertGreaterThan(before.b, before.r, "blue pennant \(before)")
        marker.color = "Red"
        v.timelineMarkers = [marker]
        let after = headPixel()
        XCTAssertGreaterThan(after.r, after.b, "red pennant after the change \(after)")
    }

    /// The ruler is drawn into the cached layer, so a start timecode or a
    /// rate that arrives after the first draw must rebuild it. It did not: a
    /// PAD opened off a share showed a ruler from 00:00:00:00 under a
    /// transport reading 01:00:03:07 until its waveform finished.
    func testTheRulerOriginAndRateArePartOfTheSignature() {
        let (v, _) = view(markers: [])
        let zero = v.computeStaticSignature()
        v.timecodeOffset = 3600
        let hour = v.computeStaticSignature()
        XCTAssertNotEqual(zero, hour, "a new start timecode must repaint the ruler")
        v.frameRate = .fps24
        XCTAssertNotEqual(hour, v.computeStaticSignature(), "a new rate must repaint the ruler")
    }

    func testTheStyleIsPartOfTheSignature() {
        let (v, _) = view(selected: true)
        let standard = v.computeStaticSignature()
        v.style = .accent(red: 0.965, green: 0.757, blue: 0.314)
        XCTAssertNotEqual(standard, v.computeStaticSignature())
    }

    // MARK: Unselected cues

    func testTheDefaultStyleKeepsTheTealForOtherCues() {
        let teal = WaveformOverlayStyle.standard
        XCTAssertEqual(teal.region.components?.map { Double($0) } ?? [],
                       [0.05, 0.58, 0.62, 0.10].map { Double(CGFloat($0)) })
        XCTAssertEqual(teal.edge.components?.map { Double($0) } ?? [],
                       [0.08, 0.75, 0.78, 0.55].map { Double(CGFloat($0)) })
        XCTAssertEqual(teal.bar.components?.map { Double($0) } ?? [],
                       [0.06, 0.55, 0.60, 0.88].map { Double(CGFloat($0)) })
    }

    func testAnAccentStyleIsGoldForEveryCueAndTheSelectedOneStandsApart() {
        let gold = WaveformOverlayStyle.accent(red: 0.965, green: 0.757, blue: 0.314)
        XCTAssertNotEqual(gold.region, WaveformOverlayStyle.tealRegion)
        XCTAssertNotEqual(gold.bar, gold.selectedBar, "the selected bar is distinct")
        XCTAssertLessThan(gold.region.alpha, gold.selectedRegion.alpha)
        XCTAssertLessThan(gold.edge.alpha, gold.selectedEdge.alpha)

        // Pixels: the unselected bar is gold-hued (red > green > blue), and
        // darker than the selected one.
        let (plainTeal, _) = view(selected: false)
        let (plain, _) = view(selected: false, style: gold)
        let (picked, _) = view(selected: true, style: gold)
        let t = pixel(of: plainTeal, x: 100, yFromTop: 120 - 8)
        let u = pixel(of: plain, x: 100, yFromTop: 120 - 8)
        let p = pixel(of: picked, x: 100, yFromTop: 120 - 8)
        XCTAssertGreaterThan(t.b, t.r, "default: teal bar \(t)")
        XCTAssertGreaterThan(u.r, u.g, "gold bar \(u)")
        XCTAssertGreaterThan(u.g, u.b, "gold bar \(u)")
        XCTAssertGreaterThan(p.r + p.g + p.b, u.r + u.g + u.b + 150, "the selected bar is much brighter: \(p) vs \(u)")
        // The full-height band, away from the bar and the ruler.
        let band = pixel(of: plain, x: 100, yFromTop: 60)
        let none = pixel(of: plain, x: 300, yFromTop: 60)
        XCTAssertGreaterThan(band.r - band.b, none.r - none.b, "the band is tinted gold: \(band) vs \(none)")
    }

    func testTheOtherCuesColoursArePartOfTheSignature() {
        let (v, _) = view(selected: false)
        let before = v.computeStaticSignature()
        var style = WaveformOverlayStyle.standard
        style.bar = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        v.style = style
        XCTAssertNotEqual(before, v.computeStaticSignature())
    }
}
