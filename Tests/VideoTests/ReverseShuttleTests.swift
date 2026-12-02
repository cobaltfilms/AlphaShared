import XCTest
import AVFoundation
@testable import AlphaSubVideo

/// The J shuttle on an item that is sound alone — the extracted WAV a DCP
/// plays against, with the picture following this engine's clock.
final class ReverseShuttleTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReverseShuttleTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Silence, so nothing is heard if the mute were ever lost.
    private func makeAudio(seconds: Int, name: String, settings: [String: Any]) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for _ in 0..<seconds { try file.write(from: buffer) }
        return url
    }

    private func makeWAV(seconds: Int) throws -> URL {
        try makeAudio(seconds: seconds, name: "clock.wav", settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ])
    }

    @MainActor
    private func loadedEngine(_ url: URL) async throws -> PlaybackEngine {
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        await engine.load(url: url)
        for _ in 0..<100 where !engine.isVideoLoaded {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(engine.isVideoLoaded)
        return engine
    }

    @MainActor
    private func settle(_ engine: PlaybackEngine, at time: Double) async throws {
        engine.seek(to: time)
        for _ in 0..<100 where abs(engine.currentTime - time) > 0.01 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: The choice

    func testNativeReverseIsOnlyForPCMSoundThePlayerCanRunBackwards() {
        typealias Mode = PlaybackEngine.ReverseShuttleMode
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: true,
                                   canPlayFastReverse: true, rate: -1), .native)
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: true,
                                   canPlayFastReverse: true, rate: -4), .native)
        // Picture, or compressed sound: the stepper, as before.
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: false, canPlayReverse: true,
                                   canPlayFastReverse: true, rate: -1), .stepped)
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: false,
                                   canPlayFastReverse: false, rate: -1), .stepped)
        // 1× backwards but not faster.
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: true,
                                   canPlayFastReverse: false, rate: -1), .native)
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: true,
                                   canPlayFastReverse: false, rate: -2), .stepped)
        XCTAssertEqual(Mode.choose(isLinearPCMAudioOnly: true, canPlayReverse: true,
                                   canPlayFastReverse: true, rate: 1), .stepped)
    }

    func testOnlyAPCMOnlyAssetQualifies() async throws {
        let wav = try makeWAV(seconds: 1)
        let wavIsPCM = await PlaybackEngine.isLinearPCMAudioOnly(AVURLAsset(url: wav))
        XCTAssertTrue(wavIsPCM)

        let aac = try makeAudio(seconds: 1, name: "clock.m4a", settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
        ])
        let aacIsPCM = await PlaybackEngine.isLinearPCMAudioOnly(AVURLAsset(url: aac))
        XCTAssertFalse(aacIsPCM)
    }

    // MARK: The clock

    /// THE BUG. The follower picture shows the frame this clock is on, and J
    /// used to move the clock a whole second every fifth of a second — so the
    /// picture could only jump. On PCM the clock now runs backwards at the
    /// rate asked for, smoothly.
    @MainActor
    func testJRunsAPCMClockBackwardsSmoothly() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 8))
        let player = try XCTUnwrap(engine.playerView)
        try await settle(engine, at: 6)

        engine.shuttleReverse()
        XCTAssertEqual(engine.direction, .reverse)
        XCTAssertEqual(player.rate, -1, "the player itself must be running backwards")

        try await Task.sleep(nanoseconds: 300_000_000)      // let it get going
        var samples: [Double] = []
        let began = Date()
        for _ in 0..<20 {
            samples.append(player.currentTime().seconds)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let elapsed = Date().timeIntervalSince(began)
        let steps = zip(samples, samples.dropFirst()).map { $0 - $1 }
        XCTAssertTrue(steps.allSatisfy { $0 >= 0 }, "the clock must only go backwards: \(samples)")
        XCTAssertLessThan(steps.max() ?? 1, 0.4, "no second-long jumps: \(steps)")
        let covered = samples[0] - player.currentTime().seconds
        XCTAssertEqual(covered, elapsed, accuracy: 0.35, "1× backwards is one second a second")

        // J again: faster, still native.
        engine.shuttleReverse()
        XCTAssertEqual(engine.rate, -2)
        XCTAssertEqual(player.rate, -2)
        // L walks it back down and out.
        engine.shuttleForward()
        XCTAssertEqual(player.rate, -1)
        engine.shuttleForward()
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertEqual(player.rate, 0)
    }

    /// Running into the start of the media parks the player without telling
    /// anyone; the engine has to notice, or it reports a shuttle that is not
    /// happening.
    @MainActor
    func testReverseParksAtTheStart() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 4))
        try await settle(engine, at: 0.4)

        engine.shuttleReverse()
        XCTAssertEqual(engine.direction, .reverse)
        for _ in 0..<60 where engine.direction != .paused {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertEqual(engine.playerView?.rate, 0)
        XCTAssertEqual(engine.currentTime, 0, accuracy: 0.05, "the published time is the start")

        // And play works straight away from there.
        engine.play()
        XCTAssertEqual(engine.direction, .forward)
        engine.pause()
    }

    /// A scrub during a reverse shuttle parks the player on purpose and puts
    /// the rate back afterwards; the end-of-media watch must not mistake that
    /// for the start of the film.
    @MainActor
    func testScrubbingDuringReverseResumesReverse() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 8))
        try await settle(engine, at: 6)
        engine.shuttleReverse()
        try await Task.sleep(nanoseconds: 200_000_000)

        engine.beginScrubbing()
        engine.scrub(to: 5)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(engine.direction, .reverse)
        engine.endScrubbing()
        XCTAssertEqual(engine.playerView?.rate, -1)
        XCTAssertEqual(engine.direction, .reverse)
        engine.pause()
    }
}
