import XCTest
import AlphaSubCore

/// The "Fix Gaps & Timing" pass. Its central rule — what counts as a *legal*
/// gap — has been wrong in both directions: once too eager, prising apart pairs
/// the conformance check had passed, and then too lax, walking straight past
/// stitched cues (out-point on the next in-point) that no delivery spec
/// accepts. Both shapes are pinned down below.
final class TimingRulesTests: XCTestCase {

    private let fps: FrameRate = .fps25

    /// Cue from `start` to `end`, in frames.
    private func cue(_ start: Int64, _ end: Int64) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: fps),
                 endTime: Timecode(totalFrames: end, frameRate: fps),
                 textBlocks: [TextBlock(plainText: "cue")])
    }

    private func run(_ subs: [Subtitle],
                     gapFrames: Int = 2,
                     minFrames: Int64 = 15,
                     maxFrames: Int64 = 300,
                     options: TimingRules.Options = .init())
        -> (subtitles: [Subtitle], result: TimingRules.Result) {
        TimingRules.fixTiming(subs, frameRate: fps, gapFrames: gapFrames,
                              minFrames: minFrames, maxFrames: maxFrames, options: options)
    }

    /// (in, out) pairs in frames. Arrays rather than tuples so XCTAssertEqual
    /// can compare them.
    private func spans(_ subs: [Subtitle]) -> [[Int64]] {
        subs.map { [$0.startTime.totalFrames, $0.endTime.totalFrames] }
    }

    // MARK: The legal-gap rule

    /// Stitched cues — one cue's out-point sitting on the next cue's in-point —
    /// are pulled apart to the full gap. The same frame ended one cue and
    /// started the next, which is what the delivery specs forbid, and the pass
    /// used to walk straight past it.
    func testStitchedCuesAreSeparated() {
        let (out, result) = run([cue(0, 100), cue(100, 200)], gapFrames: 2)
        XCTAssertEqual(spans(out), [[0, 98], [100, 200]])
        XCTAssertEqual(result.changed, 1)
        XCTAssertEqual(result.unresolvedGap, 0)
    }

    /// A house style that butts cues deliberately can still opt out.
    func testStitchedCuesAreKeptWhenSeparationIsOff() {
        let (out, result) = run([cue(0, 100), cue(100, 200)],
                                options: .init(separateStitched: false))
        XCTAssertEqual(spans(out), [[0, 100], [100, 200]])
        XCTAssertEqual(result.changed, 0, "butts are legal when the user says so")
    }

    /// A cue with no room to give still survives — and says so.
    func testStitchedPairTooTightToSeparateIsCounted() {
        let (out, result) = run([cue(100, 101), cue(101, 200)], gapFrames: 4, minFrames: 1)
        XCTAssertEqual(out[0].endTime.totalFrames, 101, "never collapsed below one frame")
        XCTAssertEqual(result.unresolvedGap, 1)
    }

    /// A gap at or above the minimum is legal and untouched.
    func testLegalGapIsLeftAlone() {
        let (out, result) = run([cue(0, 100), cue(102, 200)], gapFrames: 2)
        XCTAssertEqual(spans(out), [[0, 100], [102, 200]])
        XCTAssertEqual(result.changed, 0)
    }

    /// Strictly between 0 and the minimum is the forbidden band: open it up.
    func testGapInsideTheForbiddenBandIsOpenedToTheFullGap() {
        let (out, result) = run([cue(0, 101), cue(102, 200)], gapFrames: 4)
        XCTAssertEqual(spans(out), [[0, 98], [102, 200]], "pulled back to leave 4 frames")
        XCTAssertEqual(result.changed, 1)
    }

    /// A real overlap is always corrected.
    func testOverlapIsPulledBackToALegalGap() {
        let (out, result) = run([cue(0, 150), cue(100, 200)], gapFrames: 2)
        XCTAssertEqual(spans(out), [[0, 98], [100, 200]])
        XCTAssertEqual(result.changed, 1)
    }

    /// With separation off, a pair that was butted before the pass stays butted
    /// when a min-duration extension pushes it into overlap, instead of being
    /// forced apart.
    func testButtedPairStaysButtedWhenMinDurationWouldOverlapIt() {
        // Cue 1 is 5 frames long and butts cue 2; min duration is 15.
        let (out, _) = run([cue(0, 5), cue(5, 200)], gapFrames: 2, minFrames: 15,
                           options: .init(separateStitched: false))
        XCTAssertEqual(spans(out), [[0, 5], [5, 200]],
                       "extending would overlap; the butt is legal here, so leave it")
    }

    /// The same pair with separation on: the butt is the problem, so the
    /// out-point comes back to leave the full gap even though that makes an
    /// already-short cue shorter. The pass reports the cue as still short.
    func testButtedPairIsSeparatedEvenWhenItCannotReachTheMinimum() {
        let (out, result) = run([cue(0, 5), cue(5, 200)], gapFrames: 2, minFrames: 15)
        XCTAssertEqual(spans(out), [[0, 3], [5, 200]])
        XCTAssertEqual(result.unresolvedShort, 1)
    }

    // MARK: Durations

    func testShortCueIsExtendedToTheMinimum() {
        let (out, result) = run([cue(0, 5)], minFrames: 15)
        XCTAssertEqual(spans(out), [[0, 15]])
        XCTAssertEqual(result.changed, 1)
        XCTAssertEqual(result.unresolvedShort, 0)
    }

    /// The failure that used to be silent: the next cue starts too soon to make
    /// room, so the cue stays short and the pass says so (issue #36).
    func testCueThatCannotReachTheMinimumIsCounted() {
        let (out, result) = run([cue(0, 3), cue(6, 200)], gapFrames: 2, minFrames: 15)
        XCTAssertEqual(result.unresolvedShort, 1)
        XCTAssertLessThan(out[0].endTime.totalFrames - out[0].startTime.totalFrames, 15)
    }

    /// Over-long cues are only shortened when explicitly asked.
    func testMaxDurationIsOptOut() {
        let long = [cue(0, 500)]
        let (untouched, _) = run(long, maxFrames: 300)
        XCTAssertEqual(spans(untouched), [[0, 500]],
                       "off by default — the linter flags, it does not cut")

        let (cut, result) = run(long, maxFrames: 300,
                                options: .init(fixMinDuration: false,
                                               enforceGaps: false,
                                               fixMaxDuration: true))
        XCTAssertEqual(spans(cut), [[0, 300]])
        XCTAssertEqual(result.changed, 1)
    }

    // MARK: Invariants

    /// In-points are the subtitler's timing decisions. Nothing here may move one.
    func testInPointsAreNeverMoved() {
        let input = [cue(0, 150), cue(100, 105), cue(400, 402)]
        let (out, _) = run(input, options: .init(fixMinDuration: true,
                                                 enforceGaps: true,
                                                 fixMaxDuration: true))
        XCTAssertEqual(out.map(\.startTime.totalFrames), input.map(\.startTime.totalFrames))
    }

    /// A cue is never collapsed to zero length, whatever the constraints say.
    /// Dialogue at the bottom and a sign at the top share the screen: same
    /// in-point, same out-point. "Opening a gap" between them cut the first
    /// down to a single frame. It must be left whole and reported.
    func testSimultaneousCuesAreNotCrushed() {
        let (out, result) = run([cue(100, 200), cue(100, 200)], gapFrames: 2, minFrames: 15)
        XCTAssertEqual(out[0].endTime.totalFrames, 200)
        XCTAssertEqual(out[1].endTime.totalFrames, 200)
        XCTAssertEqual(result.changed, 0)
        XCTAssertGreaterThanOrEqual(result.unresolvedGap, 1)
    }

    /// The same on a track that is out of order.
    func testACueFollowedByAnEarlierOneIsNotCrushed() {
        let (out, result) = run([cue(500, 600), cue(100, 200)], gapFrames: 2, minFrames: 15)
        XCTAssertEqual(out[0].endTime.totalFrames, 600)
        XCTAssertGreaterThanOrEqual(result.unresolvedGap, 1)
    }

    func testCueIsNeverCollapsed() {
        let (out, _) = run([cue(100, 120), cue(100, 300)], gapFrames: 10)
        XCTAssertGreaterThanOrEqual(out[0].endTime.totalFrames, out[0].startTime.totalFrames + 1)
    }

    func testEmptyOptionsChangeNothing() {
        let input = [cue(0, 5), cue(6, 500)]
        let (out, result) = run(input, options: .init(fixMinDuration: false,
                                                      enforceGaps: false,
                                                      fixMaxDuration: false))
        XCTAssertEqual(spans(out), spans(input))
        XCTAssertEqual(result.changed, 0)
    }

    func testEmptyTrackIsHandled() {
        let (out, result) = run([])
        XCTAssertTrue(out.isEmpty)
        XCTAssertEqual(result, TimingRules.Result())
    }

    /// The last cue has no successor, so only its duration is in play.
    func testLastCueIsExtendedFreely() {
        let (out, _) = run([cue(0, 100), cue(200, 205)], minFrames: 15)
        XCTAssertEqual(spans(out), [[0, 100], [200, 215]])
    }

    /// Running the pass twice must produce the same result as running it once —
    /// otherwise the preview count and the applied count disagree.
    func testPassIsIdempotent() {
        let input = [cue(0, 3), cue(50, 52), cue(200, 500), cue(505, 507)]
        let opts = TimingRules.Options(fixMinDuration: true, enforceGaps: true, fixMaxDuration: true)
        let (once, _) = run(input, options: opts)
        let (twice, second) = run(once, options: opts)
        XCTAssertEqual(spans(once), spans(twice))
        XCTAssertEqual(second.changed, 0, "a second pass has nothing left to do")
    }

    /// The preview and the apply paths share this function, so the count the
    /// sheet shows is the count the user gets.
    func testChangedCountMatchesTheCuesThatActuallyMoved() {
        let input = [cue(0, 5), cue(100, 200), cue(300, 305)]
        let (out, result) = run(input, minFrames: 15)
        let moved = zip(input, out).filter { $0.endTime.totalFrames != $1.endTime.totalFrames }.count
        XCTAssertEqual(result.changed, moved)
        XCTAssertEqual(result.changed, 2)
    }

    // MARK: Reading speed (AlphaSUB #84)

    /// A cue of `text` from `start` to `end`.
    private func cue(_ start: Int64, _ end: Int64, _ text: String) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: fps),
                 endTime: Timecode(totalFrames: end, frameRate: fps),
                 textBlocks: text.components(separatedBy: "\n").map { TextBlock(plainText: $0) })
    }

    private func runSpeed(_ subs: [Subtitle], maxCPS: Double = 20, gapFrames: Int = 2,
                          minFrames: Int64 = 25, maxFrames: Int64 = 300,
                          options: TimingRules.Options = .init(fixReadingSpeed: true))
        -> (subtitles: [Subtitle], result: TimingRules.Result) {
        TimingRules.fixTiming(subs, frameRate: fps, gapFrames: gapFrames, minFrames: minFrames,
                              maxFrames: maxFrames, maxCPS: maxCPS, options: options)
    }

    /// 23 characters in 28 frames is 20.5 a second against a limit of 20.
    /// It used to be neither corrected nor mentioned. 23 / 20 s is
    /// 28.75 frames, so 29.
    func testACueReadTooFastIsGivenTheTimeItsTextNeeds() {
        let fast = cue(6338, 6366, "It'll rain soon, right?")
        XCTAssertEqual(fast.plainText.count, 23)
        let (out, result) = runSpeed([fast, cue(6500, 6560, "Later.")])
        XCTAssertEqual(spans(out), [[6338, 6367], [6500, 6560]])
        XCTAssertEqual(result.changed, 1)
        XCTAssertEqual(result.unresolvedFast, 0)
        XCTAssertLessThanOrEqual(out[0].cps, 20)
    }

    /// Off unless asked for, so the callers that predate it are unchanged.
    func testReadingSpeedIsNotTouchedUnlessAskedFor() {
        let fast = cue(6338, 6366, "It'll rain soon, right?")
        let (out, result) = runSpeed([fast], options: .init())
        XCTAssertEqual(spans(out), [[6338, 6366]])
        XCTAssertEqual(result.changed, 0)
        XCTAssertEqual(result.unresolvedFast, 0, "not counted either: it was not asked about")
    }

    /// With no limit there is nothing to hold a cue to.
    func testNoLimitNoCorrection() {
        let fast = cue(6338, 6366, "It'll rain soon, right?")
        let (out, _) = TimingRules.fixTiming([fast], frameRate: fps, gapFrames: 2, minFrames: 25,
                                             maxFrames: 300, options: .init(fixReadingSpeed: true))
        XCTAssertEqual(spans(out), [[6338, 6366]])
    }

    /// The next cue is the limit, as for the minimum duration: the gap is
    /// kept, and what is still too fast is counted rather than hidden.
    func testACueWithNoRoomIsExtendedAsFarAsTheGapAllowsAndCounted() {
        let fast = cue(100, 110, "Far too much text for ten frames.")   // needs 42
        let (out, result) = runSpeed([fast, cue(125, 200, "Next.")])
        XCTAssertEqual(spans(out)[0], [100, 123], "up to the two-frame gap")
        XCTAssertEqual(result.changed, 1)
        XCTAssertEqual(result.unresolvedFast, 1)
    }

    /// A line break is a character the list's CPS column counts; the pass
    /// has to satisfy the number on screen.
    func testLineBreaksCountAsTheListCountsThem() {
        let two = cue(100, 120, "Ten chars.\nTen chars.")              // 21 with the break
        XCTAssertEqual(TimingRules.readingLength(of: two), 21)
        XCTAssertEqual(TimingRules.framesToRead(two, maxCPS: 20, frameRate: fps), 27)   // 26.25
        let (out, _) = runSpeed([two])
        XCTAssertEqual(spans(out), [[100, 127]])
    }

    /// Exactly at the limit is not too fast: 20 characters in one second.
    func testACueAtTheLimitIsLeftAlone() {
        let atLimit = cue(100, 125, "Twenty characters ok")
        XCTAssertEqual(atLimit.plainText.count, 20)
        let (out, result) = runSpeed([atLimit])
        XCTAssertEqual(spans(out), [[100, 125]])
        XCTAssertEqual(result.changed, 0)
    }

    /// The maximum duration still caps, when that correction is on.
    func testMaximumDurationStillCaps() {
        let long = cue(0, 50, String(repeating: "a", count: 400))       // needs 500 frames
        let (out, result) = runSpeed([long], maxFrames: 300,
                                     options: .init(fixMaxDuration: true, fixReadingSpeed: true))
        XCTAssertEqual(spans(out), [[0, 300]])
        XCTAssertEqual(result.unresolvedFast, 1)
    }

    /// Reading speed alone is a pass.
    func testReadingSpeedAloneIsNotAnEmptySelection() {
        let only = TimingRules.Options(fixMinDuration: false, enforceGaps: false,
                                       fixMaxDuration: false, fixReadingSpeed: true)
        XCTAssertFalse(only.isEmpty)
        let fast = cue(6338, 6366, "It'll rain soon, right?")
        let (out, _) = runSpeed([fast], options: only)
        XCTAssertEqual(spans(out), [[6338, 6367]])
    }

    func testThePassIsIdempotentWithReadingSpeedOn() {
        let subs = [cue(100, 110, "Far too much text for ten frames."), cue(125, 200, "Next."),
                    cue(300, 320, "It'll rain soon, right?")]
        let once = runSpeed(subs).subtitles
        let twice = runSpeed(once)
        XCTAssertEqual(spans(twice.subtitles), spans(once))
        XCTAssertEqual(twice.result.changed, 0)
    }

    // MARK: Census

    /// What the sheet shows before anything is chosen: every event, by rule.
    func testCensusCountsEachRule() {
        let subs = [cue(0, 10, "Short."),                               // short (min 25)
                    cue(100, 128, "It'll rain soon, right?"),           // fast
                    cue(200, 260, "Stitched to the next."),
                    cue(260, 330, "And one frame from the next."),
                    cue(331, 800, "Much too long a cue."),              // long (max 300)
                    cue(790, 850, "Overlapped by the one before.")]
        let census = TimingRules.census(subs, frameRate: fps, gapFrames: 2, minFrames: 25,
                                        maxFrames: 300, maxCPS: 20)
        XCTAssertEqual(census.short, 1)
        XCTAssertEqual(census.fast, 1, "six characters in ten frames is 15 a second: short, not fast")
        XCTAssertEqual(census.stitched, 1)
        XCTAssertEqual(census.tightGaps, 2, "one frame, and an overlap")
        XCTAssertEqual(census.long, 1)
    }

    func testCensusOfACleanTrackIsEmpty() {
        let subs = [cue(0, 50, "Fine."), cue(60, 110, "Fine too.")]
        XCTAssertEqual(TimingRules.census(subs, frameRate: fps, gapFrames: 2, minFrames: 25,
                                          maxFrames: 300, maxCPS: 20), TimingRules.Census())
    }
}
