import XCTest
import AVFoundation
import AlphaSubCore
import AlphaSubWaveform
@testable import AlphaSubUI

/// A PAD read off a share takes half an hour to scan, and a waveform shown
/// only at the end looked like no waveform at all. It now fills in as the
/// audio is read, and the Classic overlay redraws each time.
@MainActor
final class WaveformProgressiveLoadTests: XCTestCase {

    private func sineWAV(seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wave-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * 48_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0 ..< Int(frames) { buffer.floatChannelData![0][i] = 0.5 * sin(Float(i) * 0.0575) }
        try file.write(from: buffer)
        return url
    }

    func testALoadEndsLoadedWithNoProgressLeftAndANewRevision() async throws {
        let url = try sineWAV(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = WaveformRenderer()
        let before = renderer.revision
        await renderer.loadAudio(from: url)
        XCTAssertTrue(renderer.isLoaded)
        XCTAssertNil(renderer.loadProgress)
        XCTAssertFalse(renderer.samples.isEmpty)
        XCTAssertGreaterThan(renderer.samples.max() ?? 0, 0.4)
        XCTAssertGreaterThan(renderer.revision, before)
    }

    func testRestoredPeaksAreNotOverwrittenByAnOlderLoad() async throws {
        let url = try sineWAV(seconds: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = WaveformRenderer()
        // Wait until the load has started (its first step bumps the
        // revision), so the restore below is the newer of the two.
        let before = renderer.revision
        let load = Task.detached { await renderer.loadAudio(from: url) }
        while renderer.revision == before { await Task.yield() }
        renderer.loadCachedSamples([0.1, 0.2, 0.3], duration: 3)
        await load.value
        XCTAssertEqual(renderer.samples, [0.1, 0.2, 0.3], "an older reading must not replace newer peaks")
        XCTAssertTrue(renderer.isLoaded)
    }

    func testANewRevisionChangesTheOverlaySignature() async throws {
        let url = try sineWAV(seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }
        let renderer = WaveformRenderer()
        let view = WaveformDrawingView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.renderer = renderer
        let empty = view.computeStaticSignature()
        await renderer.loadAudio(from: url)
        XCTAssertNotEqual(empty, view.computeStaticSignature())
    }
}
