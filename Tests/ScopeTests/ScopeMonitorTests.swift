import XCTest
import CoreVideo
@testable import AlphaSubScopes

/// The monitor is the only part of the scopes with threads in it: frames
/// arrive on a display queue, the clock ticks on its own queue, the rasters
/// are built on a third and published on the main actor. None of the pure
/// instrument tests would notice if that plumbing never delivered anything.
@MainActor
final class ScopeMonitorTests: XCTestCase {

    private func greyFrame() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 128, 72, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard let buffer else { fatalError("could not allocate a test buffer") }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 128, CVPixelBufferGetBytesPerRow(buffer) * 72)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    func testASubmittedFrameBecomesAnImage() async throws {
        let monitor = ScopeMonitor(configuration: .init(showsWaveform: true,
                                                        waveformMode: .parade,
                                                        showsVectorscope: true,
                                                        showsHistogram: true,
                                                        refreshHz: 30))
        monitor.start()
        defer { monitor.stop() }

        // Keep feeding: the monitor deliberately drops what it did not get to,
        // so a single submit could land in the gap between two ticks.
        for _ in 0..<40 {
            monitor.submit(greyFrame())
            if monitor.waveform != nil, monitor.vectorscope != nil, !monitor.histogram.isEmpty { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        XCTAssertNotNil(monitor.waveform, "no waveform after two seconds of frames")
        XCTAssertNotNil(monitor.vectorscope)
        XCTAssertEqual(monitor.histogram.count, 3)
        // Mid grey in, mid grey measured — the plumbing carried real values
        // and not a blank buffer.
        XCTAssertEqual(monitor.peak.r, 128.0 / 255.0, accuracy: 0.01)
        // And the luma readout with them: a grey's luma is its level.
        XCTAssertEqual(monitor.peakLuma, 128.0 / 255.0, accuracy: 0.01)
    }

    /// Stopping has to actually stop: a monitor left running behind a closed
    /// panel is a raster of a quarter-million samples several times a second,
    /// for nobody.
    func testStoppingClearsTheMailbox() async throws {
        let monitor = ScopeMonitor(configuration: .init(showsWaveform: true, refreshHz: 30))
        monitor.start()
        monitor.submit(greyFrame())
        try await Task.sleep(nanoseconds: 150_000_000)
        monitor.stop()

        let after = monitor.waveform
        monitor.submit(greyFrame())
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(monitor.waveform === after,
                      "a stopped monitor must not keep rasterising")
    }

    /// Changing a setting redraws at once, from the frame already there. The
    /// picture is paused when anyone adjusts a scope, so no new frame comes —
    /// and choosing another waveform mode used to do nothing until playback
    /// resumed (Paul, 2026-11-10: "les autres modes que parade ne
    /// fonctionnent pas").
    func testAChangeOfModeRedrawsFromThePausedFrame() async throws {
        let monitor = ScopeMonitor(configuration: .init(showsWaveform: true, refreshHz: 30))
        monitor.waveformSize = (width: 300, height: 64)
        monitor.start()
        defer { monitor.stop() }
        monitor.submit(greyFrame())
        try await Task.sleep(nanoseconds: 400_000_000)
        let parade = try XCTUnwrap(monitor.waveform)

        // No further frame is submitted from here on.
        monitor.configuration.waveformMode = .luma
        try await Task.sleep(nanoseconds: 400_000_000)
        let luma = try XCTUnwrap(monitor.waveform)
        XCTAssertFalse(luma === parade, "the luma trace must replace the parade without a new frame")

        monitor.configuration.traceBrightness = 2
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(monitor.waveform === luma, "and so must a move of the brightness slider")
    }

    func testNothingIsBuiltWhenNothingIsShown() async throws {
        let monitor = ScopeMonitor(configuration: .init(showsWaveform: false,
                                                        showsVectorscope: false,
                                                        showsHistogram: false,
                                                        refreshHz: 30))
        monitor.start()
        defer { monitor.stop() }
        monitor.submit(greyFrame())
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(monitor.waveform)
        XCTAssertNil(monitor.vectorscope)
        XCTAssertTrue(monitor.histogram.isEmpty)
    }
}
