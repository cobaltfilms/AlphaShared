import XCTest
@testable import AlphaSubDCPPlayback

/// Measures the REAL end-to-end pipeline throughput (read → decode → convert →
/// cache) to see whether it can sustain 24 fps, and where the time goes. The
/// CLI alone does ~200 fps 8-way at reduced res; this checks the Swift pipeline
/// achieves comparable throughput.
///
/// These are benchmarks, not correctness tests, and that distinction is the
/// whole design here. They time an eight-way parallel JPEG 2000 decode, so they
/// measure the *machine* at least as much as the pipeline: with the app also
/// running and the swap file full, the same unchanged code measured 33 fps
/// against a 36 fps bar and reported "playback has no real-time headroom".
/// Twice that has cost an investigation that ended in "the laptop was busy".
///
/// So:
///
///   * **Opt in.** An ordinary `swift test` skips them. A benchmark that fails
///     whenever a build is running is not evidence of a regression, and a suite
///     that cries wolf gets its failures ignored — including the real one.
///     Set `ALPHASUB_PERF_TESTS=1` to run them, on a machine you have quietened.
///   * **Best of N, each from a cold source.** Contention is one-sided: it can
///     only make a run slower. The fastest of several runs is therefore the
///     best estimate of what the pipeline can do, while a genuine 2×
///     regression still fails every attempt. Each attempt builds its own
///     `DCPFrameSource`, because reusing one lets the frame cache answer the
///     second run — the first draft of this did exactly that and cheerfully
///     reported 272,664 fps.
///   * **Report the load and the reduce level with the number.** A failure
///     prints every attempt, the machine's run-queue depth and the decode
///     resolution, so "the laptop was busy" is visible in the failure itself
///     instead of costing an afternoon to rediscover.
///     Deliberately not a *skip* on load: a threshold on the one-minute
///     average lags the run it is meant to describe, and a guard that quietly
///     turns failures into skips is how a real regression goes unnoticed.
///     It would also miss the case that matters most here — this pipeline is
///     as much disk as CPU, and a machine reindexing Spotlight while Time
///     Machine runs measured 27 fps at a load average of 2.7, which reads as
///     idle.
final class ThroughputTests: XCTestCase {

    /// Clearing 24 fps is not the bar. A pipeline that decodes at exactly real
    /// time drops a frame for every hiccup, and that is what "playback is
    /// broken" reports look like from the outside — it measured 33 fps against
    /// a 24 fps target and stuttered in the app. Require the same 1.5× margin
    /// the source uses to decide whether full resolution is affordable at all.
    private let requiredFPS = 24.0 * 1.5

    /// How many times to measure before believing a slow result.
    private let attempts = 3

    private var sampleMXF: URL? {
        let candidates = [
            PrivateFixtures.fixture("tears-of-steel-smpte-picture.mxf").path,
            PrivateFixtures.fixture("short-iop-picture.mxf").path,
            PrivateFixtures.fixture("short-smpte-picture.mxf").path,
        ]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The sample file, or a skip. Also enforces the opt-in.
    private func sampleURL() throws -> URL {
        guard ProcessInfo.processInfo.environment["ALPHASUB_PERF_TESTS"] == "1" else {
            throw XCTSkip("Throughput benchmark. Run with ALPHASUB_PERF_TESTS=1 on an idle machine.")
        }
        guard let url = sampleMXF else { throw XCTSkip("No sample DCP MXF.") }
        return url
    }

    /// One-minute load average per active core, or nil if it cannot be read.
    private var loadPerCore: Double? {
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) > 0 else { return nil }
        return loads[0] / Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    }

    /// Seconds elapsed, as a Double.
    private func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    /// Measures up to `attempts` times and returns the best figure, stopping as
    /// soon as one clears the bar. `body` is handed a source it alone has used,
    /// so every attempt decodes for real. Every attempt is printed, so a
    /// failure shows the spread rather than one unexplained number.
    private func bestFPS(_ label: String,
                         from url: URL,
                         _ body: (DCPFrameSource) async throws -> Double) async throws -> Double {
        var best = 0.0
        for attempt in 1...attempts {
            let src = try DCPFrameSource(pictureURL: url)
            guard await src.isAvailable else { throw XCTSkip("grk_decompress not installed.") }
            let level = await src.reduceLevel
            let fps = try await body(src)
            best = max(best, fps)
            // The reduce level belongs next to the figure: it halves the linear
            // resolution and roughly doubles the throughput, so a number read
            // without it is not comparable to any other number.
            print("\(label) attempt \(attempt)/\(attempts): "
                  + "\(String(format: "%.0f", fps)) fps (reduce=\(level))")
            if best > requiredFPS { break }
        }
        return best
    }

    /// Fails with everything needed to tell a regression from a busy laptop.
    private func assertRealTimeHeadroom(_ fps: Double,
                                        _ what: String,
                                        loadBefore: Double?) {
        if fps > requiredFPS { return }
        let load = loadBefore.map { String(format: "%.2f", $0) } ?? "unknown"
        XCTFail("\(what) has no real-time headroom: "
            + "\(String(format: "%.0f", fps)) fps, best of \(attempts), "
            + "bar is \(String(format: "%.0f", requiredFPS)) fps. "
            + "Run-queue depth per core before the run: \(load) — if that is not well "
            + "under 1, the machine was busy and this says nothing about the pipeline.")
    }

    func testPipelineThroughput() async throws {
        let url = try sampleURL()
        let n = 48
        let clock = ContinuousClock()
        let loadBefore = loadPerCore

        let fps = try await bestFPS("PIPELINE", from: url) { src in
            let t0 = clock.now
            try await withThrowingTaskGroup(of: Void.self) { group in
                for i in 0..<n {
                    group.addTask { _ = try await src.frame(at: i) }
                }
                for try await _ in group {}
            }
            return Double(n) / self.seconds(clock.now - t0)
        }
        print("PIPELINE: \(n) frames = \(String(format: "%.0f", fps)) fps")
        assertRealTimeHeadroom(fps, "pipeline", loadBefore: loadBefore)
    }

    /// Reproduces the REAL playback access pattern: consume frames one at a time
    /// in order, prefetching ahead each step — as the player's tick loop does.
    /// This is where steady-state under-buffering shows up.
    func testSequentialPlaybackKeepsUp() async throws {
        let url = try sampleURL()
        let n = 72   // 3 seconds at 24 fps
        let clock = ContinuousClock()
        let loadBefore = loadPerCore

        let fps = try await bestFPS("SEQUENTIAL PLAYBACK", from: url) { src in
            await src.prefetch(around: 0, ahead: 24, behind: 0)
            let t0 = clock.now
            for i in 0..<n {
                _ = try await src.frame(at: i)
                await src.prefetch(around: i, ahead: 24, behind: 0)
            }
            return Double(n) / self.seconds(clock.now - t0)
        }
        print("SEQUENTIAL PLAYBACK: \(n) frames = \(String(format: "%.0f", fps)) fps")
        assertRealTimeHeadroom(fps, "sequential playback", loadBefore: loadBefore)
    }
}
