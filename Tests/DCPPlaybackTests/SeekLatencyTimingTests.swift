import XCTest
import AVFoundation
@testable import AlphaSubDCPPlayback

/// How long the frame under the playhead takes to reach the screen after a
/// jump on the timeline (GitHub issue cobaltfilms/AlphaSub#7 reports about a
/// second). A benchmark: opt in with `ALPHASUB_PERF_TESTS=1`.
///
/// Drives a real DCPPlayer and display loop with a hand-moved clock, a layer
/// and the presentation observer — everything but the app's transport.
final class SeekLatencyTimingTests: XCTestCase {

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var anchor = (time: 0.0, at: 0.0, playing: false)
        private static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
        func set(_ time: Double, playing: Bool) { lock.withLock { anchor = (time, Self.now, playing) } }
        func read() -> (time: Double, isPlaying: Bool) {
            lock.withLock {
                (anchor.playing ? anchor.time + (Self.now - anchor.at) : anchor.time, anchor.playing)
            }
        }
    }

    final class Presented: @unchecked Sendable {
        private let lock = NSLock()
        private var times: [(t: Double, at: UInt64)] = []
        func note(_ t: Double) { lock.withLock { times.append((t, DispatchTime.now().uptimeNanoseconds)) } }
        func firstAt(frameTime: Double, after: UInt64) -> UInt64? {
            lock.withLock { times.first { abs($0.t - frameTime) < 0.5 / 24 && $0.at >= after }?.at }
        }
        func firstAtOrPast(_ frameTime: Double, after: UInt64) -> UInt64? {
            // Within two seconds past it: a frame of the old position that
            // lands after the jump is not the jump arriving.
            lock.withLock {
                times.first { $0.t >= frameTime - 0.5 / 24 && $0.t < frameTime + 2 && $0.at >= after }?.at
            }
        }
    }

    private func tracks() throws -> [URL] {
        guard ProcessInfo.processInfo.environment["ALPHASUB_PERF_TESTS"] == "1" else {
            throw XCTSkip("Benchmark. Run with ALPHASUB_PERF_TESTS=1 on an idle machine.")
        }
        let root = PrivateFixtures.fixture("demo-dcp/film")
        var found: [URL] = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent.hasPrefix("j2c_"), url.pathExtension == "mxf" { found.append(url) }
        }
        guard !found.isEmpty else { throw XCTSkip("no demo picture under ALPHASHARED_FIXTURES") }
        return found.sorted { $0.path < $1.path }
    }

    @MainActor
    private func measure(workers: Int, reduce: Int, label: String) async throws {
        let segments = try tracks().map { DCPFrameSource.PictureSegment(reader: try MXFPictureReader(url: $0)) }
        let source = try DCPFrameSource(segments: segments, reduceLevel: reduce,
                                        cacheCapacity: DCPDecodePolicy.cacheCapacity(forConcurrency: workers),
                                        maxConcurrentDecodes: workers)
        let frames = await source.frameCount
        let clock = Clock()
        let presented = Presented()
        let player = DCPPlayer(source: source, fps: 24)
        player.externalClock = { clock.read() }
        player.onFramePresented = { presented.note($0) }
        let layer = player.addLayer()
        defer { player.removeLayer(layer) }
        try await Task.sleep(nanoseconds: 500_000_000)

        var parked: [Double] = [], playing: [Double] = []
        let targets = [frames / 2, frames / 5, frames - 200, 300, frames / 3 * 2]
        for target in targets {
            // Parked jump, as a click on the timeline.
            let t = Double(target) / 24
            let start = DispatchTime.now().uptimeNanoseconds
            clock.set(t, playing: false)
            while presented.firstAt(frameTime: t, after: start) == nil,
                  DispatchTime.now().uptimeNanoseconds - start < 5_000_000_000 {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            if let at = presented.firstAt(frameTime: t, after: start) { parked.append(Double(at - start) / 1e6) }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        for target in targets {
            // A jump while playing: the time to the first frame at or past it.
            clock.set(Double(target + 500 > frames ? 100 : target + 500) / 24, playing: true)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let t = Double(target) / 24
            let start = DispatchTime.now().uptimeNanoseconds
            clock.set(t, playing: true)
            while presented.firstAtOrPast(t, after: start) == nil,
                  DispatchTime.now().uptimeNanoseconds - start < 5_000_000_000 {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            if let at = presented.firstAtOrPast(t, after: start) { playing.append(Double(at - start) / 1e6) }
        }
        clock.set(0, playing: false)
        func list(_ v: [Double]) -> String { v.map { String(format: "%.0f", $0) }.joined(separator: " ") }
        print("[seek] \(label): parked jump → frame on screen (ms): \(list(parked)); while playing: \(list(playing))")
    }

    @MainActor
    func testSeekLatency() async throws {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        try await measure(workers: DCPFrameSource.defaultConcurrency, reduce: 0,
                          label: "\(cores) cores, \(DCPFrameSource.defaultConcurrency) workers, full res")
        try await measure(workers: 4, reduce: 1, label: "4 workers (an 8-core Mac), reduce 1")
        try await measure(workers: 4, reduce: 0, label: "4 workers, full res")
    }

    /// The transport's half of a jump: an exact seek in the extracted WAV the
    /// app plays (AVPlayer, as PlaybackEngine.seek issues it). The picture
    /// reads `currentTime()`, so what matters is when that shows the target.
    func testTransportSeekInAFeatureLengthWAV() async throws {
        guard ProcessInfo.processInfo.environment["ALPHASUB_PERF_TESTS"] == "1" else {
            throw XCTSkip("Benchmark. Run with ALPHASUB_PERF_TESTS=1 on an idle machine.")
        }
        // 75 minutes of six-channel 16-bit silence: the shape of the cache file.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("seek-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let seconds = 75 * 60, channels = 6, rate = 48_000
        let bytes = seconds * rate * channels * 2
        var header = Data()
        func le32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { header.append(contentsOf: $0) } }
        func le16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: Array("RIFF".utf8)); le32(36 + bytes); header.append(contentsOf: Array("WAVEfmt ".utf8))
        le32(16); le16(1); le16(channels); le32(rate); le32(rate * channels * 2); le16(channels * 2); le16(16)
        header.append(contentsOf: Array("data".utf8)); le32(bytes)
        FileManager.default.createFile(atPath: url.path, contents: header)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(44 + bytes))
        try handle.close()

        let player = AVPlayer(playerItem: AVPlayerItem(url: url))
        while player.currentItem?.status != .readyToPlay { try await Task.sleep(nanoseconds: 10_000_000) }
        var visible: [Double] = [], completed: [Double] = []
        for target in [2_400.0, 600.0, 4_000.0, 30.0, 3_000.0] {
            let start = DispatchTime.now().uptimeNanoseconds
            let done = Presented()
            player.seek(to: CMTime(seconds: target, preferredTimescale: 24),
                        toleranceBefore: .zero, toleranceAfter: .zero) { _ in done.note(target) }
            while abs(player.currentTime().seconds - target) > 0.05 {
                try await Task.sleep(nanoseconds: 500_000)
            }
            visible.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            while done.firstAt(frameTime: target, after: 0) == nil { try await Task.sleep(nanoseconds: 500_000) }
            completed.append(Double(done.firstAt(frameTime: target, after: 0)! - start) / 1e6)
        }
        func list(_ v: [Double]) -> String { v.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        print("[seek] AVPlayer exact seek in a 75-min 6-ch WAV: currentTime() at target after (ms) \(list(visible)); completion \(list(completed))")
    }
}
