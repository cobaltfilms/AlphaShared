import XCTest
import SwiftUI
import AppKit
import CoreVideo
import ImageIO
import UniformTypeIdentifiers
@testable import AlphaSubScopes

/// Draws the scope panel from a real frame, to LOOK at — a trace that is too
/// dim or a graticule that fights it is not something an assertion finds.
///
///     SCOPE_RENDER_IN=/path/frame.png SCOPE_RENDER_OUT=/tmp/scopes.png \
///       swift test --filter ScopeRenderTests
///
/// Optional: SCOPE_RENDER_BRIGHTNESS (slider stops, −2…+3), SCOPE_RENDER_MODE
/// (parade | rgbOverlay | luma), SCOPE_RENDER_HISTOGRAM=1, SCOPE_RENDER_ZOOM
/// (1 | 2, the vectorscope's). Skipped without the two paths.
///
/// SCOPE_RENDER_STRIP=<width in points> draws the whole `VideoScopesView`
/// instead — titles, peak readout, settings button — from a running monitor,
/// in a pane that wide: narrow enough and it is the scrolling strip, with its
/// hint that an instrument is out of view. SCOPE_RENDER_SCROLL=<points> scrolls
/// it that far first.
@MainActor
final class ScopeRenderTests: XCTestCase {

    func testRenderTheScopePanel() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["SCOPE_RENDER_IN"], let output = env["SCOPE_RENDER_OUT"] else {
            throw XCTSkip("set SCOPE_RENDER_IN to a picture and SCOPE_RENDER_OUT to a .png path")
        }
        let buffer = try XCTUnwrap(Self.pixelBuffer(fromImageAt: URL(fileURLWithPath: input)))
        var configuration = ScopeMonitor.Configuration()
        configuration.traceBrightness = env["SCOPE_RENDER_BRIGHTNESS"].flatMap(Double.init) ?? 0
        configuration.waveformMode = env["SCOPE_RENDER_MODE"].flatMap(ScopeWaveform.Mode.init(rawValue:)) ?? .parade
        configuration.showsHistogram = env["SCOPE_RENDER_HISTOGRAM"] == "1"
        let zoom = env["SCOPE_RENDER_ZOOM"].flatMap(Double.init) ?? 1
        configuration.zoomsVectorscope = zoom > 1

        if let strip = env["SCOPE_RENDER_STRIP"].flatMap(Double.init) {
            try await renderStrip(buffer: buffer, configuration: configuration, width: strip,
                                  scroll: env["SCOPE_RENDER_SCROLL"].flatMap(Double.init) ?? 0,
                                  to: URL(fileURLWithPath: output))
            return
        }

        let grid = ScopeSampler.sample(buffer)
        let rasters = ScopeWaveform.raster(from: grid, mode: configuration.waveformMode,
                                           width: 768, height: 384, gain: configuration.traceGain,
                                           softened: true)
        let tints: [(r: Double, g: Double, b: Double)]
        switch configuration.waveformMode {
        case .luma: tints = [ScopeImage.lumaTint]
        case .rgbOverlay: tints = ScopeImage.overlayTints
        case .parade: tints = ScopeImage.channelTints
        }
        let waveform = ScopeImage.image(rasters: rasters, tints: tints,
                                        sideBySide: configuration.waveformMode == .parade)
        let vector = ScopeImage.image(colourRaster: ScopeVectorscope.colourRaster(
            from: grid, size: 384, gain: configuration.traceGain, zoom: Float(zoom)))
        let histogram = ScopeHistogram.channels(from: grid, bins: 256, sharedPeak: true)

        let panel = HStack(alignment: .top, spacing: 10) {
            WaveformDisplay(image: waveform, mode: configuration.waveformMode,
                            scale: configuration.waveformScale,
                            graticule: configuration.graticuleBrightness)
                .background(ScopePalette.background)
            VectorscopeDisplay(image: vector, zoom: zoom, graticule: configuration.graticuleBrightness)
                .aspectRatio(1, contentMode: .fit)
                .background(ScopePalette.background)
            if configuration.showsHistogram {
                HistogramDisplay(channels: histogram, graticule: configuration.graticuleBrightness)
                    .background(ScopePalette.background)
            }
        }
        .padding(8)
        .frame(width: configuration.showsHistogram ? 1100 : 820, height: 181)
        .background(Color(white: 0.11))
        .environment(\.colorScheme, .dark)

        let renderer = ImageRenderer(content: panel)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        try Self.write(image, to: URL(fileURLWithPath: output))
    }

    /// The real view in a real (off-screen) window: `ImageRenderer` does not
    /// draw a scroll view, and the scrolling strip is the point.
    private func renderStrip(buffer: CVPixelBuffer, configuration: ScopeMonitor.Configuration,
                             width: Double, scroll: Double, to url: URL) async throws {
        let monitor = ScopeMonitor(configuration: configuration)
        monitor.start()
        defer { monitor.stop() }
        for _ in 0..<60 {
            monitor.submit(buffer)
            if monitor.waveform != nil, monitor.vectorscope != nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(monitor.waveform)

        let size = CGSize(width: width, height: 180)
        let host = NSHostingView(rootView: VideoScopesView(monitor: monitor)
            .frame(width: size.width, height: size.height)
            .background(Color(white: 0.11))
            .environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 400_000_000)

        if scroll > 0, let scroller = Self.scrollView(in: host) {
            scroller.contentView.scroll(to: CGPoint(x: scroll, y: 0))
            scroller.reflectScrolledClipView(scroller.contentView)
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()

        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try Self.write(try XCTUnwrap(bitmap.cgImage), to: url)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let found = scrollView(in: child) { return found }
        }
        return nil
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private static func pixelBuffer(fromImageAt url: URL) -> CVPixelBuffer? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferCGImageCompatibilityKey: true,
                             kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }
}
