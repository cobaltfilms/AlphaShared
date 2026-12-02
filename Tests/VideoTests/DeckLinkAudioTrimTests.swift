import XCTest
@testable import AlphaSubVideo

// MARK: - Moving SDI audio against the picture
//
// The offset control was a no-op for as long as it existed: it was handed to
// the card as a stream time, and a DeckLink audio output opened as a CONTINUOUS
// stream ignores that argument — samples play in the order they arrive. An
// operator turned the knob, watched the lips, and nothing moved.
//
// In a continuous stream the offset has to be spent in samples: silence in
// front to delay the sound, samples discarded to advance it. These are the
// rules for how much, and — the part that is easy to get wrong — for only ever
// spending the DIFFERENCE.

final class DeckLinkAudioTrimTests: XCTestCase {

    func testNoOffsetPassesEveryFrameThrough() {
        var trim = DeckLinkAudioTrim()
        let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 0)
        XCTAssertEqual(plan, DeckLinkAudioTrim.Plan(silenceFrames: 0, dropFrames: 0,
                                                    passFrames: 1024))
    }

    /// 40 ms at 48 kHz is 1920 sample frames. Positive delays the sound, so the
    /// silence goes in front of it and the chunk itself is untouched.
    func testAPositiveOffsetInsertsExactlyThatMuchSilence() {
        var trim = DeckLinkAudioTrim()
        let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
        XCTAssertEqual(plan.silenceFrames, 1920)
        XCTAssertEqual(plan.dropFrames, 0)
        XCTAssertEqual(plan.passFrames, 1024)
    }

    /// The correction is spent once. Re-inserting it on every chunk would walk
    /// the sound further behind the picture with each buffer that arrives —
    /// the bug that turns a fixed trim into a runaway drift.
    func testASteadyOffsetIsPaidForOnlyOnce() {
        var trim = DeckLinkAudioTrim()
        _ = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
        for _ in 0..<50 {
            let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
            XCTAssertEqual(plan.silenceFrames, 0)
            XCTAssertEqual(plan.dropFrames, 0)
            XCTAssertEqual(plan.passFrames, 1024)
        }
        XCTAssertEqual(trim.appliedOffsetFrames, 1920)
    }

    /// Advancing the sound means throwing samples away, and a discard bigger
    /// than one chunk has to carry over rather than being silently forgotten.
    func testANegativeOffsetDiscardsAcrossAsManyChunksAsItTakes() {
        var trim = DeckLinkAudioTrim()
        let first = trim.plan(chunkFrames: 512, offsetMilliseconds: -40)   // owes 1920
        XCTAssertEqual(first.dropFrames, 512)
        XCTAssertEqual(first.passFrames, 0)
        XCTAssertEqual(first.silenceFrames, 0)

        var discarded = first.dropFrames
        for _ in 0..<3 {
            let next = trim.plan(chunkFrames: 512, offsetMilliseconds: -40)
            discarded += next.dropFrames
        }
        XCTAssertEqual(discarded, 1920, "the whole 40 ms is eventually thrown away")

        let after = trim.plan(chunkFrames: 512, offsetMilliseconds: -40)
        XCTAssertEqual(after.dropFrames, 0, "and then it stops")
        XCTAssertEqual(after.passFrames, 512)
    }

    /// An operator steps through the menu: 40, then 60. The second step is
    /// worth 20 ms, not another 40.
    func testRaisingTheOffsetCostsOnlyTheDifference() {
        var trim = DeckLinkAudioTrim()
        _ = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
        let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 60)
        XCTAssertEqual(plan.silenceFrames, 960)   // 20 ms
        XCTAssertEqual(trim.appliedOffsetFrames, 2880)
    }

    /// Stepping back down has to take the silence out again, by discarding.
    func testLoweringTheOffsetGivesTheTimeBack() {
        var trim = DeckLinkAudioTrim()
        _ = trim.plan(chunkFrames: 4096, offsetMilliseconds: 100)
        let plan = trim.plan(chunkFrames: 4096, offsetMilliseconds: 0)
        XCTAssertEqual(plan.silenceFrames, 0)
        XCTAssertEqual(plan.dropFrames, 4096)
        XCTAssertEqual(trim.appliedOffsetFrames, 0)
    }

    /// A discard still owed and a delay newly asked for must cancel, not queue
    /// up and fight each other over the chunks that follow.
    func testAPendingDiscardIsCancelledByGoingBackTheOtherWay() {
        var trim = DeckLinkAudioTrim()
        _ = trim.plan(chunkFrames: 128, offsetMilliseconds: -100)   // owes 4800, spends 128
        let plan = trim.plan(chunkFrames: 128, offsetMilliseconds: 0)
        XCTAssertEqual(plan.silenceFrames, 128,
                       "only the 128 already discarded need putting back")
        XCTAssertEqual(plan.dropFrames, 0)
        XCTAssertEqual(trim.appliedOffsetFrames, 0)
    }

    /// The card's buffer is gone when the output restarts, and the silence that
    /// was in front of the audio went with it — so the trim has to be spent
    /// again rather than assumed still in place.
    func testRestartingTheOutputSpendsTheTrimAgain() {
        var trim = DeckLinkAudioTrim()
        _ = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
        trim.reset()
        XCTAssertEqual(trim.appliedOffsetFrames, 0)
        let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 40)
        XCTAssertEqual(plan.silenceFrames, 1920)
    }

    /// A continuous stream cannot take silence back once it is queued, so a
    /// nonsense value must not be able to stuff a minute of it into the card.
    func testAnAbsurdOffsetIsClamped() {
        var trim = DeckLinkAudioTrim(sampleRate: 48_000, maximumTrimSeconds: 1.0)
        let plan = trim.plan(chunkFrames: 1024, offsetMilliseconds: 60_000)
        XCTAssertEqual(plan.silenceFrames, 48_000)
    }

    func testAnEmptyChunkAsksForNothing() {
        var trim = DeckLinkAudioTrim()
        XCTAssertEqual(trim.plan(chunkFrames: 0, offsetMilliseconds: 40),
                       DeckLinkAudioTrim.Plan())
        XCTAssertEqual(trim.appliedOffsetFrames, 0, "and does not bank the offset")
    }
}
