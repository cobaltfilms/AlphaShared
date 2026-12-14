import XCTest
import AVFoundation
@testable import AlphaSubDCPPlayback

/// A parked frame is shown at the viewer's resolution even when playback
/// decodes one level down (GitHub issue cobaltfilms/AlphaSub#42).
final class ParkedFrameResolutionTests: XCTestCase {

    private let twoK = J2KCodestreamInfo(width: 2048, height: 1080, componentCount: 3, precision: 12, rsiz: 3)
    private let fourK = J2KCodestreamInfo(width: 4096, height: 2160, componentCount: 3, precision: 12, rsiz: 4)

    func testLevelFollowsTheViewerInDevicePixels() {
        // A 1440-point-wide viewer: 1440 pixels on a standard screen, 2880 on
        // a Retina one. The picture fits by width.
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 1440, height: 760)), 0)
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 2880, height: 1520)), 0)
        // Half the picture or less: one level down is still a pixel per pixel.
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 1024, height: 540)), 1)
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 1000, height: 2000)), 1)
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 400, height: 300)), 2)
        // A tall, narrow viewer fits by width; a wide, short one by height.
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 1100, height: 4000)), 0)
        XCTAssertEqual(twoK.reduceLevel(toCover: CGSize(width: 4000, height: 541)), 0)
        // 4K on a 5K screen wants every pixel; on a 1080p one, 2K is enough.
        XCTAssertEqual(fourK.reduceLevel(toCover: CGSize(width: 5120, height: 2700)), 0)
        XCTAssertEqual(fourK.reduceLevel(toCover: CGSize(width: 1920, height: 1080)), 1)
        XCTAssertNil(twoK.reduceLevel(toCover: .zero))
    }

    func testAFrameFromAProviderIsNeverRefined() async throws {
        final class Flat: DCPPlanarPictureProvider, @unchecked Sendable {
            let frameCount = 10
            func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
                DCPPlanarFrame(width: 4, height: 2, precision: 12, planarData: Data(count: 4 * 2 * 3 * 2))
            }
        }
        let source = try DCPFrameSource(segments: [.init(provider: Flat())])
        let refined = try await source.refinedFrame(at: 0, toCover: CGSize(width: 4000, height: 2000))
        XCTAssertNil(refined)
    }

    // MARK: Real picture

    private func pictureTrack() throws -> URL {
        let root = PrivateFixtures.fixture("demo-dcp/film")
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent.hasPrefix("j2c_"), url.pathExtension == "mxf" { return url }
        }
        throw XCTSkip(PrivateFixtures.skipMessage("demo-dcp/film/<package>/j2c_*.mxf",
                                                  in: PrivateFixtures.fixturesVariable))
    }

    /// The reporter's case: a machine that decodes 2K one level down to play
    /// in real time, on a Retina viewer.
    func testParkedFrameIsDecodedForTheViewer() async throws {
        let url = try pictureTrack()
        try XCTSkipIf(!GrokDecoder().isAvailable, "grk_decompress not available")
        let source = try DCPFrameSource(pictureURL: url, reduceLevel: 1)
        let playback = try await source.frame(at: 0)
        let start = DispatchTime.now().uptimeNanoseconds
        let retina = try await source.refinedFrame(at: 0, toCover: CGSize(width: 2880, height: 1520))
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        print(String(format: "[parked-frame] playback decode %d×%d; refined for a 2880×1520 viewer: %d×%d in %.0f ms",
                     playback.width, playback.height, retina?.width ?? 0, retina?.height ?? 0, ms))
        XCTAssertEqual(playback.width, 1024)
        XCTAssertEqual(retina?.width, 2048)
        // A viewer the playback decode already covers is left alone.
        let small = try await source.refinedFrame(at: 0, toCover: CGSize(width: 1000, height: 540))
        XCTAssertNil(small)
        // Playback's own cache still holds the playback decode.
        let again = try await source.frame(at: 0)
        XCTAssertEqual(again.width, 1024)
    }

    final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (Double, Bool) = (0, false)
        func set(_ time: Double, playing: Bool) { lock.withLock { value = (time, playing) } }
        func read() -> (time: Double, isPlaying: Bool) { lock.withLock { value } }
    }

    @MainActor
    func testTheDisplayLoopRefinesOnlyAParkedFrame() async throws {
        let url = try pictureTrack()
        try XCTSkipIf(!GrokDecoder().isAvailable, "grk_decompress not available")

        let clock = ManualClock()
        clock.set(10.0 / 24, playing: false)
        let parked = DCPPlayer(source: try DCPFrameSource(pictureURL: url, reduceLevel: 1), fps: 24)
        parked.externalClock = { clock.read() }
        let layer = parked.addLayer()
        parked.setViewportPixelSize(CGSize(width: 2880, height: 1520), for: layer)
        try await waitFor { parked.refinedSizeForTesting() != nil }
        XCTAssertEqual(parked.refinedSizeForTesting()?.width, 2048)
        parked.removeLayer(layer)

        // Playing: the playback decode is what is shown, nothing more.
        let moving = ManualClock()
        moving.set(10.0 / 24, playing: true)
        let playing = DCPPlayer(source: try DCPFrameSource(pictureURL: url, reduceLevel: 1), fps: 24)
        playing.externalClock = { moving.read() }
        let playingLayer = playing.addLayer()
        playing.setViewportPixelSize(CGSize(width: 2880, height: 1520), for: playingLayer)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertNil(playing.refinedSizeForTesting())
        playing.removeLayer(playingLayer)
    }

    /// A parked player whose refinement is held in flight for `hold` seconds.
    @MainActor
    private func playerRefining(clock: ManualClock, hold: Double = 3) async throws
        -> (DCPPlayer, AVSampleBufferDisplayLayer, DCPFrameSource) {
        let url = try pictureTrack()
        try XCTSkipIf(!GrokDecoder().isAvailable, "grk_decompress not available")
        let source = try DCPFrameSource(pictureURL: url, reduceLevel: 1)
        await source.setRefineDelayForTesting(nanoseconds: UInt64(hold * 1e9))
        clock.set(10.0 / 24, playing: false)
        let player = DCPPlayer(source: source, fps: 24)
        player.externalClock = { clock.read() }
        let layer = player.addLayer()
        player.setViewportPixelSize(CGSize(width: 2880, height: 1520), for: layer)
        try await waitFor { player.refinementStateForTesting()?.inFlight == true }
        return (player, layer, source)
    }

    @MainActor
    func testPlayCancelsARefinementInFlight() async throws {
        let clock = ManualClock()
        let (player, layer, _) = try await playerRefining(clock: clock)
        defer { player.removeLayer(layer) }
        clock.set(10.0 / 24, playing: true)
        try await waitFor { player.refinementStateForTesting()?.inFlight == false }
        XCTAssertGreaterThanOrEqual(player.refinementStateForTesting()?.cancelled ?? 0, 1)
        clock.set(20.0 / 24, playing: false)
        try await Task.sleep(nanoseconds: 100_000_000)
        // Held three seconds in flight; had it not been cancelled it would
        // land now, on a frame the playhead has left.
        try await Task.sleep(nanoseconds: 3_000_000_000)
        XCTAssertNotEqual(player.refinementStateForTesting()?.lastFrame, 10)
    }

    @MainActor
    func testASeekCancelsTheRefinementAndRefinesTheNewFrame() async throws {
        let clock = ManualClock()
        let (player, layer, source) = try await playerRefining(clock: clock)
        defer { player.removeLayer(layer) }
        await source.setRefineDelayForTesting(nanoseconds: 0)
        clock.set(50.0 / 24, playing: false)
        try await waitFor { player.refinementStateForTesting()?.lastFrame == 50 }
        XCTAssertGreaterThanOrEqual(player.refinementStateForTesting()?.cancelled ?? 0, 1)
        XCTAssertEqual(player.refinementStateForTesting()?.lastSize?.width, 2048)
    }

    @MainActor
    func testAResizeCancelsTheRefinementForTheOldSize() async throws {
        let clock = ManualClock()
        let (player, layer, source) = try await playerRefining(clock: clock)
        defer { player.removeLayer(layer) }
        await source.setRefineDelayForTesting(nanoseconds: 0)
        // Smaller than the playback decode: nothing to refine any more.
        player.setViewportPixelSize(CGSize(width: 1000, height: 540), for: layer)
        try await waitFor { player.refinementStateForTesting()?.inFlight == false }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertNil(player.refinementStateForTesting()?.lastSize)
        XCTAssertGreaterThanOrEqual(player.refinementStateForTesting()?.cancelled ?? 0, 1)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 10) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
