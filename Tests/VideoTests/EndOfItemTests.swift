import XCTest
import AVFoundation
@testable import AlphaSubVideo
import AlphaSubCore

/// The transport at the end of the media. AVPlayer stops by itself there
/// (`actionAtItemEnd = .pause`); the engine has to say so — Play shown, one
/// press to start again — and show the last frame, not the duration. Every
/// other way the player's rate drops to 0 must leave playback alone.
///
/// The items are muted silence, as in ReverseShuttleTests: nothing is heard.
final class EndOfItemTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("EndOfItemTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func makeWAV(seconds: Int, name: String = "clock.wav") throws -> URL {
        let url = scratch.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for _ in 0..<seconds { try file.write(from: buffer) }
        return url
    }

    @MainActor
    private func loadedEngine(_ url: URL, engine: PlaybackEngine = PlaybackEngine()) async throws -> PlaybackEngine {
        engine.localOutputMuted = true
        engine.frameRate = .fps25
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

    @MainActor
    private func waitUntil(_ condition: () -> Bool, seconds: Double = 3) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: The end of the item

    @MainActor
    func testPlayingToTheEndPausesShowsTheLastFrameAndOnePlayRestarts() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: 0.7)
        engine.play()
        XCTAssertEqual(engine.direction, .forward)
        try await waitUntil { engine.direction == .paused }

        XCTAssertEqual(engine.direction, .paused, "the transport shows Play")
        XCTAssertEqual(engine.playerView?.rate, 0)
        XCTAssertNotNil(engine.endedAt)
        XCTAssertEqual(engine.currentTime, engine.duration - 1.0 / 25, accuracy: 0.001,
                       "the last frame, not the duration")
        XCTAssertEqual(engine.currentTimecode, Timecode.fromSeconds(engine.duration - 1.0 / 25, frameRate: .fps25))

        // One press: from the start.
        engine.togglePlayPause()
        XCTAssertEqual(engine.direction, .forward)
        try await waitUntil { engine.currentTime < 0.5 }
        XCTAssertLessThan(engine.currentTime, 0.5, "restarted from the start")
        engine.pause()
    }

    @MainActor
    func testAfterASeekPlayStartsFromWhereTheOperatorSought() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: 0.8)
        engine.play()
        try await waitUntil { engine.direction == .paused }
        XCTAssertEqual(engine.direction, .paused)

        // A ruler click: the frame is shown, and the transport stays paused.
        try await settle(engine, at: 0.4)
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertEqual(engine.currentTime, 0.4, accuracy: 0.01)
        engine.play()
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertGreaterThanOrEqual(engine.playerView?.currentTime().seconds ?? 0, 0.39,
                                    "from the sought position, not from the start")
        engine.pause()
    }

    // MARK: Only the end of THIS item

    @MainActor
    func testAnEndReportedForAReplacedItemIsIgnored() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2, name: "first.wav"))
        let staleToken = engine.loadToken
        _ = try await loadedEngine(try makeWAV(seconds: 2, name: "second.wav"), engine: engine)
        XCTAssertNotEqual(engine.loadToken, staleToken)
        try await settle(engine, at: 0.2)
        engine.play()
        engine.itemDidPlayToEnd(token: staleToken)
        XCTAssertEqual(engine.direction, .forward, "the sound re-read's old item does not stop the new one")
        XCTAssertNil(engine.endedAt)
        engine.pause()
    }

    @MainActor
    func testTheEndNotificationIsWiredToTheCurrentItemOnly() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        let other = AVPlayerItem(url: try makeWAV(seconds: 1, name: "other.wav"))
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: other)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(engine.endedAt, "another item's end")
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime,
                                        object: engine.playerView?.currentItem)
        try await waitUntil { engine.endedAt != nil }
        XCTAssertNotNil(engine.endedAt, "the current item's end")
    }

    // MARK: Every other rate of 0 leaves playback alone

    /// A seek while playing parks the player for a moment: still playing.
    @MainActor
    func testASeekWhilePlayingKeepsPlaying() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 3))
        try await settle(engine, at: 0.2)
        engine.play()
        engine.seek(to: 1.5)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(engine.direction, .forward)
        XCTAssertNil(engine.endedAt)
        engine.pause()
    }

    /// A scrub parks the player at rate 0 and gives the rate back.
    @MainActor
    func testAScrubWhilePlayingResumes() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 3))
        try await settle(engine, at: 0.2)
        engine.play()
        engine.beginScrubbing()
        engine.scrub(to: 2.0)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(engine.direction, .forward)
        engine.endScrubbing()
        XCTAssertEqual(engine.direction, .forward)
        XCTAssertEqual(engine.playerView?.rate, 1)
        engine.pause()
    }

    /// A new item (the sound read again) replaces the old one; the
    /// transport's state is the loader's to decide, not an end's.
    @MainActor
    func testReplacingTheItemIsNotAnEnd() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2, name: "a.wav"))
        try await settle(engine, at: 0.5)
        engine.play()
        _ = try await loadedEngine(try makeWAV(seconds: 2, name: "b.wav"), engine: engine)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(engine.endedAt)
        engine.pause()
    }

    /// The reverse shuttle stops at the start through its own observer; an
    /// end is never involved.
    @MainActor
    func testReverseToTheStartIsStillTheReverseObserversAndNotAnEnd() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2))
        try await settle(engine, at: 0.3)
        engine.shuttleReverse()
        try await waitUntil { engine.direction == .paused }
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertNil(engine.endedAt)
        engine.play()
        XCTAssertEqual(engine.direction, .forward)
        XCTAssertLessThan(engine.playerView?.currentTime().seconds ?? 1, 0.2,
                          "from the start it parked at, as before")
        engine.pause()
    }

    // MARK: Pure rules

    func testOnlyTheEndIsShownAsTheLastFrame() {
        XCTAssertEqual(PlaybackEngine.displayedTime(150, duration: 150, frameRate: 25), 150 - 0.04, accuracy: 1e-9)
        XCTAssertEqual(PlaybackEngine.displayedTime(150.01, duration: 150, frameRate: 25), 150 - 0.04, accuracy: 1e-9)
        XCTAssertEqual(PlaybackEngine.displayedTime(149.99, duration: 150, frameRate: 25), 149.99,
                       "within the last frame: untouched")
        XCTAssertEqual(PlaybackEngine.displayedTime(12.5, duration: 150, frameRate: 25), 12.5)
        XCTAssertEqual(PlaybackEngine.displayedTime(3, duration: 0, frameRate: 25), 3, "no duration yet")
    }

    func testPlayRestartsOnlyFromWhereTheItemEnded() {
        XCTAssertTrue(PlaybackEngine.isStillAtEnd(now: 150, endedAt: 150, frameRate: 25))
        XCTAssertTrue(PlaybackEngine.isStillAtEnd(now: 149.99, endedAt: 150, frameRate: 25))
        XCTAssertFalse(PlaybackEngine.isStillAtEnd(now: 149.9, endedAt: 150, frameRate: 25), "sought since")
        XCTAssertFalse(PlaybackEngine.isStillAtEnd(now: .nan, endedAt: 150, frameRate: 25))
    }
}
