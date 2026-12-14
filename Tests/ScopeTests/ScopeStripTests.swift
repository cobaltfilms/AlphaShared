import XCTest
import SwiftUI
import AppKit
import CoreVideo
@testable import AlphaSubScopes

/// The strip as it is put on screen: its colours, its controls, and a setting
/// moved in the settings panel reaching the instruments drawn beside it.
/// Rendered in an off-screen window, as `ScopeRenderTests` does.
@MainActor
final class ScopeStripTests: XCTestCase {

    /// A horizontal ramp, so every column of the waveform has a trace.
    private func rampFrame() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 128, 72, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { fatalError("could not allocate a test buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<72 {
            for x in 0..<128 {
                let value = UInt8(x * 2)
                base[y * row + x * 4] = value
                base[y * row + x * 4 + 1] = value
                base[y * row + x * 4 + 2] = value
                base[y * row + x * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func host<V: View>(_ view: V, size: CGSize) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// Summed brightness of the view as drawn now.
    private func brightness(of view: NSView) -> Double {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 0 }
        view.cacheDisplay(in: view.bounds, to: rep)
        var sum = 0.0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                sum += Double(rep.colorAt(x: x, y: y)?.brightnessComponent ?? 0)
            }
        }
        return sum
    }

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

    /// A move of either slider changes the strip that is on screen — at
    /// once, from the frame already measured, with the settings panel up.
    /// The sliders write `monitor.configuration` through their bindings
    /// (SwiftUI draws them itself, so there is no NSSlider here to move);
    /// what is checked is that the strip, which observes the same monitor,
    /// redraws from that write.
    func testABrightnessSettingRedrawsTheStrip() async throws {
        let monitor = ScopeMonitor(configuration: .init(showsWaveform: true, showsVectorscope: true,
                                                        refreshHz: 30))
        monitor.start()
        defer { monitor.stop() }
        for _ in 0..<40 {
            monitor.submit(rampFrame())
            if monitor.waveform != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(monitor.waveform)

        let (stripWindow, strip) = host(VideoScopesView(monitor: monitor), size: CGSize(width: 700, height: 180))
        defer { stripWindow.orderOut(nil) }
        let (panelWindow, _) = host(ScopeSettingsPanel(monitor: monitor), size: CGSize(width: 270, height: 420))
        defer { panelWindow.orderOut(nil) }
        try await Task.sleep(nanoseconds: 300_000_000)
        let start = brightness(of: strip)

        monitor.configuration.graticuleBrightness = 0
        try await Task.sleep(nanoseconds: 300_000_000)
        let noGraticule = brightness(of: strip)
        XCTAssertLessThan(noGraticule, start, "the graticule turned off draws a darker strip")

        monitor.configuration.traceBrightness = ScopeMonitor.Configuration.traceBrightnessRange.upperBound
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertGreaterThan(brightness(of: strip), noGraticule, "a brighter trace draws a brighter strip")
    }
}
