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
        XCTAssertEqual(engine.currentTime, engine.duration, accuracy: 0.001,
                       "the playback time itself is unchanged: an out point marked here is the duration")
        XCTAssertEqual(engine.currentTimecode, Timecode.fromSeconds(engine.duration - 1.0 / 25, frameRate: .fps25),
                       "the readout shows the last frame, not the duration")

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

    /// A ruler click, then Play before the seek has landed: from the click,
    /// not from the start (the player still reports the end until it lands).
    @MainActor
    func testPlayBeforeASeekLandsPlaysFromTheSeek() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: 0.8)
        engine.play()
        try await waitUntil { engine.direction == .paused }
        XCTAssertNotNil(engine.endedAt)

        engine.seek(to: 0.4)            // no wait: Play at once
        XCTAssertNil(engine.endedAt, "a seek clears the end")
        engine.play()
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertGreaterThanOrEqual(engine.playerView?.currentTime().seconds ?? 0, 0.39,
                                    "from the click, not from the start")
        engine.pause()
    }

    /// Steps, scrubs and reverse clear the end too.
    @MainActor
    func testEveryMoveOfThePlayheadClearsTheEnd() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        for move in 0..<3 {
            try await settle(engine, at: engine.duration)
            engine.itemDidPlayToEnd(token: engine.loadToken)
            XCTAssertNotNil(engine.endedAt)
            switch move {
            case 0: engine.stepBackward()
            case 1: engine.beginScrubbing(); engine.scrub(to: 0.3); engine.endScrubbing()
            default: engine.shuttleReverse(); engine.pause()
            }
            XCTAssertNil(engine.endedAt, "move \(move)")
        }
    }

    /// Stepped onto the last frame, with no end recorded: one Play starts
    /// again from the start, as after an end.
    @MainActor
    func testPlayOnTheLastFrameRestartsFromTheStart() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: engine.duration - 1.0 / 25)
        XCTAssertNil(engine.endedAt)
        engine.togglePlayPause()
        XCTAssertEqual(engine.direction, .forward, "one press plays")
        try await waitUntil { engine.currentTime < 0.5 }
        XCTAssertLessThan(engine.currentTime, 0.5, "from the start")
        engine.pause()

        // The frame before the last is not the end.
        try await settle(engine, at: engine.duration - 2.0 / 25)
        engine.play()
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertGreaterThan(engine.playerView?.currentTime().seconds ?? 0, 0.5)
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
        try await settle(engine, at: engine.duration)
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

    /// The same notification posted at the START (reverse into the start),
    /// after the transport is already parked there: not an end.
    @MainActor
    func testAnEndPostedAtTheStartIsNotTheEnd() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: 0)
        engine.itemDidPlayToEnd(token: engine.loadToken)
        XCTAssertNil(engine.endedAt)
    }

    // MARK: Unload

    @MainActor
    func testUnloadLeavesNothingToPlayAndALoadWorksAfterIt() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2))
        try await settle(engine, at: 1)
        engine.play()
        engine.unload()
        XCTAssertNil(engine.playerView?.currentItem)
        XCTAssertFalse(engine.isVideoLoaded)
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertEqual(engine.duration, 0)
        XCTAssertEqual(engine.currentTime, 0)
        _ = try await loadedEngine(try makeWAV(seconds: 1, name: "next.wav"), engine: engine)
        XCTAssertEqual(engine.duration, 1, accuracy: 0.01)
    }

    // MARK: A host's resume is not the operator's Play

    /// After a load (a CPL shortened under the playhead), a resume on the last
    /// frame stays there, paused — it never jumps to the start and rolls.
    @MainActor
    func testResumeOnTheLastFrameStaysThere() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 1))
        try await settle(engine, at: engine.duration - 1.0 / 25)
        engine.resume()
        XCTAssertEqual(engine.direction, .paused)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(engine.currentTime, engine.duration - 1.0 / 25, accuracy: 0.01, "no jump to the start")

        // Where the item ended: the same.
        try await settle(engine, at: engine.duration)
        engine.itemDidPlayToEnd(token: engine.loadToken)
        engine.resume()
        XCTAssertEqual(engine.direction, .paused)
    }

    @MainActor
    func testResumeElsewherePlaysOnFromThere() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2))
        engine.seek(to: 0.6)            // in flight: counts as where it is going
        engine.resume()
        XCTAssertEqual(engine.direction, .forward)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertGreaterThanOrEqual(engine.playerView?.currentTime().seconds ?? 0, 0.59)
        engine.pause()
    }

    // MARK: One numbering of loads

    /// An unload while a load is still reading its file: the load does not
    /// mount, and the emptied player stays empty.
    @MainActor
    func testALoadSupersededByAnUnloadDoesNotMount() async throws {
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        let url = try makeWAV(seconds: 2)
        let before = engine.loadRequest
        let loading = Task { await engine.load(url: url) }
        // The load has asked (taken its number) and is reading the file; the
        // unload comes in the same turn, before it can mount.
        while engine.loadRequest == before { await Task.yield() }
        engine.unload()
        let mounted = await loading.value
        XCTAssertFalse(mounted, "it says it was superseded")
        XCTAssertEqual(engine.loadToken, engine.loadRequest, "the unload is the current one")
        XCTAssertNil(engine.playerView?.currentItem, "the superseded load did not mount")
        XCTAssertFalse(engine.isVideoLoaded)
    }

    /// A number reserved at the call: an unload asked after it, even before
    /// the load has started, supersedes it.
    @MainActor
    func testAReservedLoadIsSupersededByAnUnloadAskedAfterIt() async throws {
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        let url = try makeWAV(seconds: 2)
        let request = engine.reserveLoad()
        let loading = Task { await engine.load(url: url, reserved: request) }
        engine.unload()
        let mounted = await loading.value
        XCTAssertFalse(mounted)
        XCTAssertNil(engine.playerView?.currentItem)
    }

    /// A newer load supersedes an older one still reading.
    @MainActor
    func testANewerLoadWins() async throws {
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        let first = try makeWAV(seconds: 3, name: "first.wav")
        let second = try makeWAV(seconds: 1, name: "second.wav")
        let before = engine.loadRequest
        let older = Task { await engine.load(url: first) }
        while engine.loadRequest == before { await Task.yield() }
        let newer = await engine.load(url: second)
        let olderMounted = await older.value
        XCTAssertTrue(newer)
        XCTAssertFalse(olderMounted)
        for _ in 0..<100 where !engine.isVideoLoaded { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(engine.duration, 1, accuracy: 0.05, "the newer load's item")
    }

    /// A seek on an item since unloaded does not write its time.
    @MainActor
    func testASeekLandingAfterAnUnloadIsIgnored() async throws {
        let engine = try await loadedEngine(try makeWAV(seconds: 2))
        engine.seek(to: 1.5)
        engine.unload()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(engine.currentTime, 0)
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

    func testTheLastFrameIsTheEndForPlay() {
        XCTAssertTrue(PlaybackEngine.isOnLastFrame(150, duration: 150, frameRate: 25))
        XCTAssertTrue(PlaybackEngine.isOnLastFrame(149.96, duration: 150, frameRate: 25), "the last frame")
        XCTAssertFalse(PlaybackEngine.isOnLastFrame(149.92, duration: 150, frameRate: 25), "the one before")
        XCTAssertFalse(PlaybackEngine.isOnLastFrame(.nan, duration: 150, frameRate: 25))
        XCTAssertFalse(PlaybackEngine.isOnLastFrame(0, duration: 0, frameRate: 25), "nothing loaded")
    }
}
