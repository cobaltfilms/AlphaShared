import XCTest
import AVFoundation
@testable import AlphaSubVideo
import AlphaSubCore

/// A transport for a composition with no sound of its own, on the real
/// engine: its length to the frame, seek and step to the frame, its end, and
/// running backwards. Nothing is written to disk.
final class SilentTransportTests: XCTestCase {

    /// A silence file of the tests' own: none of them touches the real one.
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("silent-transport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    @MainActor
    private func loaded(frames: Int, num: Int, den: Int = 1,
                        frameRate: FrameRate, muted: Bool = true) async throws -> PlaybackEngine {
        let engine = PlaybackEngine()
        engine.localOutputMuted = muted
        engine.frameRate = frameRate
        let request = engine.reserveLoad()
        let asset = try await SilentTransport.asset(frames: frames, editRateNum: num, editRateDen: den,
                                                            directory: directory)
        let mounted = await engine.load(asset: asset, reserved: request)
        XCTAssertTrue(mounted)
        for _ in 0..<100 where !engine.isVideoLoaded { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(engine.isVideoLoaded, "the player takes it as an item")
        return engine
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, seconds: Double = 5) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    @MainActor
    private func settle(_ engine: PlaybackEngine, at time: Double) async throws {
        engine.seek(to: time)
        try await waitUntil { abs(engine.currentTime - time) < 1e-6 }
    }

    // MARK: Length

    func testTheDurationIsExactAtEveryRate() async throws {
        for (num, den, frames) in [(24, 1, 3_601), (25, 1, 2_501), (30, 1, 1_799), (48, 1, 7_201),
                                   (24_000, 1001, 1_000), (24, 1, 259_200)] {
            let d = SilentTransport.duration(frames: frames, editRateNum: num, editRateDen: den)
            XCTAssertEqual(d, CMTime(value: CMTimeValue(frames * den), timescale: CMTimeScale(num)))
            let asset = try await SilentTransport.asset(frames: frames, editRateNum: num, editRateDen: den,
                                                            directory: directory)
            let loaded = try await asset.load(.duration)
            XCTAssertEqual(CMTimeCompare(loaded, d), 0, "\(frames) at \(num)/\(den): \(loaded.value)/\(loaded.timescale)")
        }
    }

    @MainActor
    func testTheEngineTakesItsLengthToTheFrame() async throws {
        for (num, rate, frames) in [(24, FrameRate.fps24, 61), (25, .fps25, 63), (30, .fps30, 47), (48, .fps48, 101)] {
            let engine = try await loaded(frames: frames, num: num, frameRate: rate)
            XCTAssertEqual(engine.duration, Double(frames) / Double(num), accuracy: 1e-9,
                           "\(frames) frames at \(num): not a whole number of seconds")
            XCTAssertEqual(engine.audioChannelCount, 0, "no channels")
            engine.unload()
        }
    }

    /// A feature's length, and 23.976: still exact, still the same small file.
    @MainActor
    func testAThreeHourCompositionAt23976() async throws {
        let engine = try await loaded(frames: 258_942, num: 24_000, den: 1001, frameRate: .fps23_976)
        XCTAssertEqual(engine.duration, 258_942.0 * 1001 / 24_000, accuracy: 1e-9)
        let size = try FileManager.default.attributesOfItem(atPath: SilentTransport.silenceFile(in: directory).path)[.size] as? Int
        XCTAssertEqual(size, SilentTransport.silenceFileByteCount)
        XCTAssertLessThan(SilentTransport.silenceFileByteCount, 10_000)
        try await settle(engine, at: 258_941.0 * 1001 / 24_000)
        XCTAssertTrue(PlaybackEngine.isOnLastFrame(engine.currentTime, duration: engine.duration,
                                                   frameRate: FrameRate.fps23_976.value))
    }

    // MARK: Seek, step

    @MainActor
    func testSeekAndStepToTheFrame() async throws {
        let engine = try await loaded(frames: 61, num: 24, frameRate: .fps24)
        try await settle(engine, at: 17.0 / 24)
        XCTAssertEqual(engine.playerView?.currentTime().seconds ?? -1, 17.0 / 24, accuracy: 1e-6)
        engine.stepForward()
        try await waitUntil { abs(engine.currentTime - 18.0 / 24) < 1e-6 }
        XCTAssertEqual(engine.currentTime, 18.0 / 24, accuracy: 1e-6)
        engine.stepBackward()
        try await waitUntil { abs(engine.currentTime - 17.0 / 24) < 1e-6 }
        engine.stepBackward()
        try await waitUntil { abs(engine.currentTime - 16.0 / 24) < 1e-6 }
        XCTAssertEqual(engine.currentTime, 16.0 / 24, accuracy: 1e-6)
        XCTAssertEqual(engine.currentTimecode, Timecode.fromSeconds(16.0 / 24, frameRate: .fps24))
    }

    // MARK: Play, end

    @MainActor
    func testItPlaysToItsEndAndTheEndIsThisLoads() async throws {
        let engine = try await loaded(frames: 30, num: 25, frameRate: .fps25)
        try await settle(engine, at: 0.9)
        let token = engine.loadToken
        engine.play()
        XCTAssertEqual(engine.direction, .forward)
        try await waitUntil { engine.direction == .paused }
        XCTAssertEqual(engine.direction, .paused, "stopped at its end")
        XCTAssertNotNil(engine.endedAt, "the end-of-item notification came")
        XCTAssertEqual(engine.loadToken, token, "for this load")
        XCTAssertEqual(engine.currentTimecode, Timecode.fromSeconds(29.0 / 25, frameRate: .fps25),
                       "the readout shows the last frame")
        engine.togglePlayPause()
        XCTAssertEqual(engine.direction, .forward, "one press restarts")
        try await waitUntil { engine.currentTime < 0.5 }
        XCTAssertLessThan(engine.currentTime, 0.5)
        engine.pause()
    }

    @MainActor
    func testPlayingAdvancesTheClock() async throws {
        let engine = try await loaded(frames: 240, num: 24, frameRate: .fps24)
        let player = try XCTUnwrap(engine.playerView)
        engine.play()
        try await waitUntil { player.currentTime().seconds > 0.05 }
        let t0 = player.currentTime().seconds, wall0 = Date()
        try await Task.sleep(nanoseconds: 500_000_000)
        let moved = player.currentTime().seconds - t0, elapsed = Date().timeIntervalSince(wall0)
        XCTAssertEqual(moved / elapsed, 1, accuracy: 0.1, "the clock runs in silence, at the right rate")
        engine.pause()
    }

    /// Not muted, as in the app: the clock runs the same.
    @MainActor
    func testUnmutedItPlaysAtRateOne() async throws {
        let engine = try await loaded(frames: 240, num: 24, frameRate: .fps24, muted: false)
        let player = try XCTUnwrap(engine.playerView)
        engine.play()
        try await waitUntil { player.currentTime().seconds > 0.05 }
        let t0 = player.currentTime().seconds, wall0 = Date()
        try await Task.sleep(nanoseconds: 500_000_000)
        let moved = player.currentTime().seconds - t0, elapsed = Date().timeIntervalSince(wall0)
        XCTAssertEqual(moved / elapsed, 1, accuracy: 0.1)
        engine.pause()
    }

    /// The file's own probe lands after the mount: a silent mount straight
    /// after a sound must not end up with the sound's channels.
    @MainActor
    func testASoundsLateProbeDoesNotLandOnTheSilentTransport() async throws {
        let wav = directory.appendingPathComponent("six.wav")
        try Self.wav(channels: 6, frames: 4_800).write(to: wav)
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        let (release, released) = AsyncStream<Void>.makeStream()
        engine.audioTrackProbe = { _ in
            for await _ in release { break }
            return (6, "5.1")
        }
        let first = engine.reserveLoad()
        let sound = await engine.load(url: wav, reserved: first)
        XCTAssertTrue(sound)
        let probe = try XCTUnwrap(engine.audioProbeTask)

        let second = engine.reserveLoad()
        let silent = await engine.load(asset: try await SilentTransport.asset(frames: 48, editRateNum: 24,
                                                                              directory: directory),
                                       reserved: second)
        XCTAssertTrue(silent)
        XCTAssertEqual(engine.audioChannelCount, 0)

        released.yield()
        await probe.value                      // the probe has landed, or been refused
        XCTAssertEqual(engine.audioChannelCount, 0, "the sound's probe is not the silent transport's")
        XCTAssertNil(engine.audioLayoutDescription)
        _ = released
    }

    /// The same probe, for the item still mounted, does land.
    @MainActor
    func testAProbeForTheMountedItemLands() async throws {
        let wav = directory.appendingPathComponent("six.wav")
        try Self.wav(channels: 6, frames: 4_800).write(to: wav)
        let engine = PlaybackEngine()
        engine.localOutputMuted = true
        engine.audioTrackProbe = { _ in (6, "5.1") }
        let request = engine.reserveLoad()
        let mounted = await engine.load(url: wav, reserved: request)
        XCTAssertTrue(mounted)
        await engine.audioProbeTask?.value
        XCTAssertEqual(engine.audioChannelCount, 6)
    }

    /// The silence file, if it goes, is written again.
    func testADeletedSilenceFileIsWrittenAgain() async throws {
        _ = try await SilentTransport.asset(frames: 24, editRateNum: 24, directory: directory)
        let file = try SilentTransport.silenceFile(in: directory)
        try FileManager.default.removeItem(at: file)
        let asset = try await SilentTransport.asset(frames: 24, editRateNum: 24, directory: directory)
        let loaded = try await asset.load(.duration)
        XCTAssertEqual(CMTimeCompare(loaded, CMTime(value: 24, timescale: 24)), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    static func wav(channels: Int, frames: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(frames * channels * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(UInt16(channels))
        u32(48_000); u32(UInt32(48_000 * channels * 2)); u16(UInt16(channels * 2)); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        d.append(Data(count: Int(bytes)))
        return d
    }

    // MARK: Backwards, shuttle

    @MainActor
    func testItRunsBackwardsAndShuttles() async throws {
        let engine = try await loaded(frames: 240, num: 24, frameRate: .fps24)
        let player = try XCTUnwrap(engine.playerView)
        try await settle(engine, at: 6)
        engine.shuttleReverse()
        XCTAssertEqual(engine.direction, .reverse)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertLessThan(player.currentTime().seconds, 5.9, "backwards")
        engine.shuttleForward()          // out of reverse
        XCTAssertEqual(engine.direction, .paused)

        engine.shuttleForward()
        engine.shuttleForward()
        XCTAssertEqual(engine.rate, 2)
        XCTAssertEqual(player.rate, 2, "forward shuttle")
        engine.pause()
    }

    /// Reversing into the start parks it there, as with sound.
    @MainActor
    func testReverseParksAtTheStart() async throws {
        let engine = try await loaded(frames: 24, num: 24, frameRate: .fps24)
        try await settle(engine, at: 0.3)
        engine.shuttleReverse()
        try await waitUntil { engine.direction == .paused }
        XCTAssertEqual(engine.direction, .paused)
        XCTAssertNil(engine.endedAt, "the start is not the end")
    }
}
