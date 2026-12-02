import XCTest
@testable import AlphaSubDCPPlayback

/// Pure tests for ReelSegmentMap — the global↔local frame mapping that
/// DCPFrameSource uses to play multi-reel DCPs. No MXF, no decode: just the
/// index maths that concatenates per-reel frame counts into one timeline.
final class ReelSegmentMapTests: XCTestCase {

    func testEmptyMap() {
        let m = ReelSegmentMap(counts: [])
        XCTAssertEqual(m.total, 0)
        XCTAssertNil(m.locate(0))
        XCTAssertNil(m.locate(100))
    }

    func testSingleSegment() {
        let m = ReelSegmentMap(counts: [100])
        XCTAssertEqual(m.total, 100)
        XCTAssertEqual(m.offsets, [0])
        XCTAssertEqual(m.locate(0)?.segment, 0)
        XCTAssertEqual(m.locate(0)?.local, 0)
        XCTAssertEqual(m.locate(99)?.segment, 0)
        XCTAssertEqual(m.locate(99)?.local, 99)
        XCTAssertNil(m.locate(100), "out of range")
        XCTAssertNil(m.locate(-1))
    }

    func testMultiSegmentBoundaries() {
        // Three reels: 100, 200, 50 frames → total 350.
        let m = ReelSegmentMap(counts: [100, 200, 50])
        XCTAssertEqual(m.total, 350)
        XCTAssertEqual(m.offsets, [0, 100, 300])
        // Reel 0: 0–99
        XCTAssertEqual(m.locate(0), ReelSegmentMap.Location(segment: 0, local: 0))
        XCTAssertEqual(m.locate(99), ReelSegmentMap.Location(segment: 0, local: 99))
        // Reel 1: 100–299
        XCTAssertEqual(m.locate(100), ReelSegmentMap.Location(segment: 1, local: 0))
        XCTAssertEqual(m.locate(299), ReelSegmentMap.Location(segment: 1, local: 199))
        // Reel 2: 300–349
        XCTAssertEqual(m.locate(300), ReelSegmentMap.Location(segment: 2, local: 0))
        XCTAssertEqual(m.locate(349), ReelSegmentMap.Location(segment: 2, local: 49))
        // Out of range
        XCTAssertNil(m.locate(350))
    }

    func testSegmentWithZeroFramesIsSkipped() {
        // A composition may carry a sound-only reel (no picture). The frame
        // source skips those, so the map never sees a zero count — but guard
        // against it anyway.
        let m = ReelSegmentMap(counts: [100, 0, 50])
        XCTAssertEqual(m.total, 150)
        XCTAssertEqual(m.locate(99)?.segment, 0)
        XCTAssertEqual(m.locate(99)?.local, 99)
        XCTAssertEqual(m.locate(100)?.segment, 2)
        XCTAssertEqual(m.locate(100)?.local, 0)
        XCTAssertEqual(m.locate(149)?.segment, 2)
        XCTAssertEqual(m.locate(149)?.local, 49)
    }

    func testFrameAtReelBoundaryLandsInNextReel() {
        // The first frame of reel N+1 is the global frame at offset[N]+count[N].
        let m = ReelSegmentMap(counts: [100, 100])
        // Global frame 100 is the FIRST frame of reel 1, not the last of reel 0.
        let loc = m.locate(100)
        XCTAssertEqual(loc?.segment, 1)
        XCTAssertEqual(loc?.local, 0)
    }
}