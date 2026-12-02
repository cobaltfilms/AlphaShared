import XCTest
import CoreVideo
@testable import AlphaSubDCPPlayback

/// Picture from a provider — a linked video before export — goes through the
/// same window, cache and conversion as a track file, without Grok.
final class DCPPlanarProviderTests: XCTestCase {

    /// Frames whose planes are all one level, `index * 100`, recording which
    /// file frames were asked for.
    final class FakeProvider: DCPPlanarPictureProvider, @unchecked Sendable {
        let frameCount: Int
        let width = 64, height = 32
        private let lock = NSLock()
        private var asked: [Int] = []

        init(frameCount: Int) { self.frameCount = frameCount }

        var requests: [Int] { lock.withLock { asked } }

        func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
            lock.withLock { asked.append(index) }
            let level = UInt16(index * 100)
            let samples = [UInt16](repeating: level.littleEndian, count: width * height * 3)
            return DCPPlanarFrame(width: width, height: height, precision: 12,
                                  planarData: samples.withUnsafeBytes { Data($0) })
        }
    }

    func testAProviderPlaysWithoutADecoder() async throws {
        let provider = FakeProvider(frameCount: 10)
        let source = try DCPFrameSource(segments: [.init(provider: provider)])
        let available = await source.isAvailable
        let count = await source.frameCount
        XCTAssertTrue(available)
        XCTAssertEqual(count, 10)

        let frame = try await source.frame(at: 4)
        XCTAssertEqual(frame.width, 64)
        XCTAssertEqual(frame.height, 32)
        XCTAssertEqual(CVPixelBufferGetWidth(frame.pixelBuffer), 64)
        XCTAssertTrue(provider.requests.contains(4))
    }

    func testTheReelWindowPicksTheFileFrames() async throws {
        let first = FakeProvider(frameCount: 10)
        let second = FakeProvider(frameCount: 10)
        // Reel 1 plays file frames 3…6, reel 2 frames 0…4.
        let source = try DCPFrameSource(segments: [
            .init(provider: first, entryPoint: 3, duration: 4),
            .init(provider: second, entryPoint: 0, duration: 5),
        ])
        let count = await source.frameCount
        XCTAssertEqual(count, 9)

        _ = try await source.frame(at: 0)
        _ = try await source.frame(at: 3)
        _ = try await source.frame(at: 4)
        XCTAssertTrue(first.requests.contains(3))
        XCTAssertTrue(first.requests.contains(6))
        XCTAssertFalse(first.requests.contains(7), "past the reel's out point")
        XCTAssertTrue(second.requests.contains(0))
    }

    func testBrighterPlanesMakeABrighterPicture() async throws {
        let provider = FakeProvider(frameCount: 30)
        let source = try DCPFrameSource(segments: [.init(provider: provider)])
        let dark = try await source.frame(at: 2)
        let bright = try await source.frame(at: 25)
        XCTAssertLessThan(meanGreen(dark.pixelBuffer), meanGreen(bright.pixelBuffer))
    }

    private func meanGreen(_ buffer: CVPixelBuffer) -> Double {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return 0 }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var total = 0.0
        for y in 0..<h {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w { total += Double(line[x * 4 + 1]) }   // BGRA
        }
        return total / Double(w * h)
    }
}

/// The decode window as the frame source applies it, in both directions.
final class DCPFrameSourceWindowTests: XCTestCase {

    /// Never finishes a frame until cancelled, so what is in flight can be
    /// read without racing the decodes.
    private struct StuckProvider: DCPPlanarPictureProvider {
        let frameCount: Int
        func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
            try await Task.sleep(nanoseconds: 60_000_000_000)
            throw CancellationError()
        }
    }

    func testAReverseWindowArmsBelowThePlayhead() async throws {
        let source = try DCPFrameSource(segments: [.init(provider: StuckProvider(frameCount: 1_000))],
                                        maxConcurrentDecodes: 2)
        await source.reposition(to: 500, ahead: 2, behind: 16, descending: true)
        let armed = await source.inFlightFrames
        XCTAssertEqual(armed, Array(484...502))
        await source.flush()
    }

    /// The frames a reverse shuttle is about to show survive a stale-cancel;
    /// the ones it has left do not.
    func testAReverseCancelKeepsTheLeadAndDropsTheRest() async throws {
        let source = try DCPFrameSource(segments: [.init(provider: StuckProvider(frameCount: 1_000))],
                                        maxConcurrentDecodes: 2)
        // A forward window, as left behind by play…
        await source.reposition(to: 500, ahead: 16, behind: 2)
        var armed = await source.inFlightFrames
        XCTAssertEqual(armed, Array(498...516))
        // …then the turn: one frame back, leading downwards.
        await source.reposition(to: 499, ahead: 2, behind: 16,
                                cancelStale: true, descending: true)
        armed = await source.inFlightFrames
        XCTAssertEqual(armed, Array(483...501))
        await source.flush()
    }

    func testTheWindowIsClampedAtTheStartOfTheReel() async throws {
        let source = try DCPFrameSource(segments: [.init(provider: StuckProvider(frameCount: 1_000))],
                                        maxConcurrentDecodes: 2)
        await source.reposition(to: 3, ahead: 2, behind: 16, descending: true)
        let armed = await source.inFlightFrames
        XCTAssertEqual(armed, Array(0...5))
        await source.flush()
    }
}

/// The whole follower — clock, display loop, window, frame source — run
/// backwards without a screen: a provider stands in for the decoder and a
/// frame observer for the layer.
final class DCPReversePlaybackTests: XCTestCase {

    /// Takes as long over a frame as a slow decode does.
    private struct SlowProvider: DCPPlanarPictureProvider {
        let frameCount: Int
        let seconds: Double
        func planarFrame(at index: Int) async throws -> DCPPlanarFrame {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            let samples = [UInt16](repeating: 0, count: 64 * 32 * 3)
            return DCPPlanarFrame(width: 64, height: 32, precision: 12,
                                  planarData: samples.withUnsafeBytes { Data($0) })
        }
    }

    /// Plays three seconds backwards at 1× from the 20 s mark and reports
    /// what reached the observer.
    @MainActor
    private func playBackwards(rate claimed: Double?) async throws -> (presented: Int, dropped: Int) {
        // 200 ms a frame is longer than the two-frame trail (83 ms at 24 fps)
        // and well inside the sixteen-frame lead (667 ms); twelve at once is
        // 60 frames a second, so throughput is not what is being tested.
        let source = try DCPFrameSource(
            segments: [.init(provider: SlowProvider(frameCount: 600, seconds: 0.2))],
            maxConcurrentDecodes: 12)
        let player = DCPPlayer(source: source, fps: 24)
        let began = Date()
        player.externalClock = { (max(0, 20 - Date().timeIntervalSince(began)), true) }
        if let claimed { player.externalRate = { claimed } }
        player.setFrameObserver({ _ in }, for: "test")
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let totals = player.frameTotals
        player.setFrameObserver(nil, for: "test")
        await source.flush()
        return totals
    }

    /// Seventy-two frames go by. Nearly all of them must be shown.
    @MainActor
    func testAClockRunningBackwardsShowsItsFrames() async throws {
        let inferred = try await playBackwards(rate: nil)
        XCTAssertGreaterThanOrEqual(inferred.presented, 55,
                                    "direction read from the frames: \(inferred)")
        let told = try await playBackwards(rate: -1)
        XCTAssertGreaterThanOrEqual(told.presented, 55, "direction supplied: \(told)")
    }

    /// THE BUG, reproduced: tell the loop the clock is going forwards while it
    /// runs backwards and it arms the window it always used to — sixteen
    /// frames where the playhead has been, two where it is going — and almost
    /// nothing arrives in time.
    @MainActor
    func testTheForwardWindowStarvesAReverseClock() async throws {
        let starved = try await playBackwards(rate: 1)
        XCTAssertLessThanOrEqual(starved.presented, 12, "\(starved)")
    }
}
