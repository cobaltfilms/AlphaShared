import XCTest
@testable import AlphaSubVideo

/// The routed output reads samples by the media position the player's clock
/// asks for, not in arrival order.
final class SourceRingTests: XCTestCase {

    private func read(_ ring: SourceRing, _ frames: Int, at start: Int64) -> [Float] {
        var out = [Float](repeating: .nan, count: frames * ring.channels)
        out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, frames: frames, at: start) }
        return out
    }

    private func write(_ ring: SourceRing, _ samples: [Float], at start: Int64) {
        samples.withUnsafeBufferPointer { ring.write($0.baseAddress!, frames: samples.count / ring.channels, at: start) }
    }

    func testReadsByPositionAndSilenceOutsideWhatIsHeld() {
        let ring = SourceRing(channels: 2, capacityFrames: 8)
        write(ring, [1, -1, 2, -2, 3, -3], at: 100)
        XCTAssertEqual(read(ring, 2, at: 101), [2, -2, 3, -3])
        XCTAssertEqual(read(ring, 2, at: 102), [3, -3, 0, 0], "not yet arrived is silence, never stale samples")
        XCTAssertEqual(read(ring, 1, at: 99), [0, 0])
    }

    func testFollowsOnAcrossWritesAndWrapsTheStorage() {
        let ring = SourceRing(channels: 1, capacityFrames: 4)
        write(ring, [1, 2, 3], at: 0)
        write(ring, [4, 5, 6], at: 3)
        XCTAssertEqual(ring.validStart, 2, "only the last capacity's worth is kept")
        XCTAssertEqual(read(ring, 4, at: 2), [3, 4, 5, 6])
        XCTAssertEqual(read(ring, 1, at: 1), [0])
    }

    /// A seek: what was held belongs to another part of the film.
    func testADiscontinuityStartsAgain() {
        let ring = SourceRing(channels: 1, capacityFrames: 8)
        write(ring, [1, 2, 3], at: 0)
        write(ring, [9, 9], at: 48_000)
        XCTAssertEqual(read(ring, 1, at: 1), [0])
        XCTAssertEqual(read(ring, 2, at: 48_000), [9, 9])
    }
}
