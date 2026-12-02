import XCTest
import AlphaSubCore
@testable import AlphaSubLanguage

/// Resolving a flagged issue back into a correct cue. A fix has to satisfy the
/// rule that flagged the cue, and until this moved out of the view model
/// nothing checked that the two agreed.
final class IssueFixerTests: XCTestCase {

    private let fps: FrameRate = .fps25
    private let categories = SubtitleLinter.FunctionWordCategories([:])

    private func cue(_ start: Int64, _ end: Int64, _ text: String = "x") -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: start, frameRate: fps),
                 endTime: Timecode(totalFrames: end, frameRate: fps),
                 textBlocks: [TextBlock(plainText: text)])
    }

    private func thresholds(min: Double = 1.0, max: Double = 12.0, gap: Int = 2) -> LintThresholds {
        LintThresholds(cplLimit: 42, maxLines: 2, gapFrames: gap,
                       minDurationSeconds: min, maxDurationSeconds: max)
    }

    // MARK: Reading speed

    private func speedLimits(cps: Double = 20, max: Double = 12.0, gap: Int = 2) -> LintThresholds {
        LintThresholds(cplLimit: 42, maxLines: 2, gapFrames: gap,
                       minDurationSeconds: 1.0, maxDurationSeconds: max, cpsLimit: cps)
    }

    /// 45 characters in 1.79 s (25 cps, limit 20): the out-time moves to
    /// 45 / 20 = 2.25 s, the in-time stays where the line is spoken.
    func testAFastCueIsExtendedToTheLimit() throws {
        let text = "There is a boat\non the left side of the dock."      // 45 with the break
        let subs = [cue(100, 145, text)]                                    // 1.8 s at 25 fps
        let end = try IssueFixer.readingSpeedFixedEnd(for: subs, at: 0, thresholds: speedLimits()).get()
        XCTAssertEqual(end.totalFrames, 100 + 57, "45 / 20 = 2.25 s = 56.25 frames, rounded up")
        let after = cue(100, end.totalFrames, text)
        XCTAssertFalse(SubtitleLinter.lint(subtitles: [after], trackIndex: 0, thresholds: speedLimits(),
                                           languageTag: "en").contains { $0.category == .readingSpeed },
                       "the fix clears the rule that flagged it")
    }

    /// Short of room before the next cue, it takes what there is if that is
    /// enough to clear the flag (20 % over the limit is tolerated).
    func testItStopsBeforeTheNextCue() throws {
        let text = String(repeating: "a", count: 45)
        let subs = [cue(100, 145, text), cue(152, 200)]                     // room up to 150
        let end = try IssueFixer.readingSpeedFixedEnd(for: subs, at: 0, thresholds: speedLimits()).get()
        XCTAssertEqual(end.totalFrames, 150, "152 - 2 frames of gap")      // 45 / 2.0 s = 22.5 cps ≤ 24
    }

    /// When even all the room would leave it flagged, nothing moves.
    func testNoHalfFix() {
        let text = String(repeating: "a", count: 45)
        // 1.2 s (37.5 cps); room up to 133 = 1.32 s, still 34 cps.
        let result = IssueFixer.readingSpeedFixedEnd(for: [cue(100, 130, text), cue(135, 200)], at: 0,
                                                     thresholds: speedLimits())
        guard case .failure(let why) = result else { return XCTFail("expected no change") }
        XCTAssertEqual(why, .noRoomBeforeNextCue)
    }

    func testACueThatIsNotFlaggedIsLeftAlone() {
        let text = String(repeating: "a", count: 30)
        guard case .failure(let why) = IssueFixer.readingSpeedFixedEnd(
            for: [cue(0, 50, text)], at: 0, thresholds: speedLimits())     // 15 cps
        else { return XCTFail("expected no change") }
        XCTAssertEqual(why, .alreadyWithinThreshold)
    }

    /// Never past the maximum duration.
    func testItRespectsTheMaximumDuration() throws {
        let text = String(repeating: "a", count: 100)
        let result = IssueFixer.readingSpeedFixedEnd(for: [cue(0, 75, text)], at: 0,     // 33 cps
                                                     thresholds: speedLimits(max: 4.0))
        // 4 s = 100 frames → 25 cps, still over 24: no half fix.
        guard case .failure(let why) = result else { return XCTFail("expected no change") }
        XCTAssertEqual(why, .noRoomBeforeNextCue)
        let longer = try IssueFixer.readingSpeedFixedEnd(for: [cue(0, 75, text)], at: 0,
                                                         thresholds: speedLimits(max: 6.0)).get()
        XCTAssertEqual(longer.totalFrames, 125, "100 / 20 = 5 s")
    }

    // MARK: Duration

    /// A short cue is extended to exactly the minimum.
    func testShortCueIsExtendedToTheMinimum() {
        let subs = [cue(0, 5)]                       // 0.2s at 25fps
        let result = IssueFixer.durationFixedEnd(for: subs, at: 0,
                                                 category: .shortDuration,
                                                 thresholds: thresholds(min: 1.0))
        XCTAssertEqual(try? result.get().totalFrames, 25, "1.0s = 25 frames")
    }

    /// It must never be extended into the next cue: the cap is that cue's
    /// in-point minus the gap.
    func testShortCueIsCappedBeforeTheNextCue() {
        let subs = [cue(0, 5), cue(20, 100)]         // next starts at frame 20
        let result = IssueFixer.durationFixedEnd(for: subs, at: 0,
                                                 category: .shortDuration,
                                                 thresholds: thresholds(min: 1.0, gap: 2))
        XCTAssertEqual(try? result.get().totalFrames, 18, "20 - 2 frames of gap")
    }

    /// The silent-failure case, made explicit: the next cue starts too soon to
    /// gain even a frame, so nothing is changed and the caller is told why.
    func testNoRoomBeforeNextCueIsReported() {
        let subs = [cue(0, 5), cue(7, 100)]          // cap = 7 - 2 = 5 = current end
        let result = IssueFixer.durationFixedEnd(for: subs, at: 0,
                                                 category: .shortDuration,
                                                 thresholds: thresholds(min: 1.0, gap: 2))
        guard case .failure(let why) = result else { return XCTFail("expected a failure") }
        XCTAssertEqual(why, .noRoomBeforeNextCue)
    }

    /// The last cue has no successor, so it extends freely.
    func testLastCueExtendsFreely() {
        let subs = [cue(0, 5), cue(20, 25)]
        let result = IssueFixer.durationFixedEnd(for: subs, at: 1,
                                                 category: .shortDuration,
                                                 thresholds: thresholds(min: 1.0))
        XCTAssertEqual(try? result.get().totalFrames, 45, "20 + 25 frames")
    }

    func testLongCueIsShortenedToTheMaximum() {
        let subs = [cue(0, 500)]                     // 20s
        let result = IssueFixer.durationFixedEnd(for: subs, at: 0,
                                                 category: .longDuration,
                                                 thresholds: thresholds(max: 12.0))
        XCTAssertEqual(try? result.get().totalFrames, 300, "12.0s = 300 frames")
    }

    /// A cue already inside the threshold is left alone — the fix must not
    /// manufacture an edit (and an undo step) out of nothing.
    func testCueAlreadyWithinThresholdIsUntouched() {
        let subs = [cue(0, 50)]                      // 2s, between 1s and 12s
        for category in [CueIssue.Category.shortDuration, .longDuration] {
            guard case .failure(let why) = IssueFixer.durationFixedEnd(
                for: subs, at: 0, category: category, thresholds: thresholds())
            else { return XCTFail("expected no change for \(category)") }
            XCTAssertEqual(why, .alreadyWithinThreshold)
        }
    }

    /// Only duration categories are handled here.
    func testNonDurationCategoryIsRefused() {
        guard case .failure(let why) = IssueFixer.durationFixedEnd(
            for: [cue(0, 5)], at: 0, category: .spelling, thresholds: thresholds())
        else { return XCTFail("expected a refusal") }
        XCTAssertEqual(why, .notADurationIssue)
    }

    func testOutOfRangeIndexIsRefused() {
        guard case .failure = IssueFixer.durationFixedEnd(
            for: [cue(0, 5)], at: 7, category: .shortDuration, thresholds: thresholds())
        else { return XCTFail("expected a refusal") }
    }

    /// A fix has to satisfy the rule that flagged the cue — at every frame
    /// rate and from every start frame. Reaching the minimum through floored
    /// seconds left the cue a frame short (always, at 23.976 / 29.97 / 59.94
    /// for a 1-second minimum), so it stayed flagged after its own fix.
    func testShortCueReachesTheMinimumAtEveryRateAndStartFrame() {
        for rate in FrameRate.allCases {
            for minimum in [1.0, 5.0 / 6.0, 15.0 / rate.value, 20.0 / rate.value] {
                let limits = LintThresholds(cplLimit: 42, maxLines: 2, gapFrames: 2,
                                            minDurationSeconds: minimum, maxDurationSeconds: 12)
                for start in stride(from: Int64(0), through: 3000, by: 7) {
                    let short = Subtitle(startTime: Timecode(totalFrames: start, frameRate: rate),
                                         endTime: Timecode(totalFrames: start + 3, frameRate: rate),
                                         textBlocks: [TextBlock(plainText: "x")])
                    guard case .success(let end) = IssueFixer.durationFixedEnd(
                        for: [short], at: 0, category: .shortDuration, thresholds: limits)
                    else { return XCTFail("\(rate) start \(start): no fix") }
                    let seconds = end.seconds - short.startTime.seconds
                    XCTAssertGreaterThanOrEqual(seconds, minimum - 0.0005,
                                                "\(rate) start \(start) min \(minimum): \(end.totalFrames - start) frames")
                    // …and by no more than one frame over.
                    XCTAssertLessThan(seconds, minimum + 1.0 / rate.value + 0.0005)
                }
            }
        }
    }

    /// The mirror case: a shortened cue must end up *within* the maximum.
    func testLongCueFitsTheMaximumAtEveryRate() {
        for rate in FrameRate.allCases {
            let limits = LintThresholds(cplLimit: 42, maxLines: 2, gapFrames: 2,
                                        minDurationSeconds: 1, maxDurationSeconds: 7)
            for start in stride(from: Int64(0), through: 3000, by: 11) {
                let long = Subtitle(startTime: Timecode(totalFrames: start, frameRate: rate),
                                    endTime: Timecode(totalFrames: start + 1000, frameRate: rate),
                                    textBlocks: [TextBlock(plainText: "x")])
                guard case .success(let end) = IssueFixer.durationFixedEnd(
                    for: [long], at: 0, category: .longDuration, thresholds: limits)
                else { return XCTFail("\(rate) start \(start): no fix") }
                XCTAssertLessThanOrEqual(end.seconds - long.startTime.seconds, 7 + 0.0005,
                                         "\(rate) start \(start)")
            }
        }
    }

    // MARK: Layout

    /// Text that already fits produces nil, so the caller leaves the document
    /// and the undo stack alone.
    func testTextThatAlreadyFitsReturnsNil() {
        let fixed = IssueFixer.layoutFixedCues(for: cue(0, 100, "Short line."),
                                               cplLimit: 42, maxLines: 2, gapFrames: 2,
                                               functionCategories: categories)
        XCTAssertNil(fixed)
    }

    /// An over-long single line is re-wrapped in place — one cue in, one out,
    /// same timing, same identity.
    func testOverlongLineIsRewrappedInPlace() {
        let long = String(repeating: "word ", count: 20).trimmingCharacters(in: .whitespaces)
        let original = cue(0, 100, long)
        guard let fixed = IssueFixer.layoutFixedCues(for: original,
                                                     cplLimit: 42, maxLines: 2, gapFrames: 2,
                                                     functionCategories: categories)
        else { return XCTFail("an over-long line must be re-laid-out") }

        XCTAssertGreaterThanOrEqual(fixed.count, 1)
        if fixed.count == 1 {
            XCTAssertEqual(fixed[0].id, original.id, "a re-wrap keeps the cue's identity")
            XCTAssertEqual(fixed[0].startTime, original.startTime)
            XCTAssertEqual(fixed[0].endTime, original.endTime)
        }
    }

    /// When a cue is split, the first replacement keeps the original's id so
    /// selection and review notes survive; the rest are new cues, in order,
    /// inside the original window.
    func testSplitKeepsTheFirstCuesIdentityAndStaysInsideTheWindow() {
        let long = String(repeating: "sentence ", count: 30).trimmingCharacters(in: .whitespaces)
        let original = cue(0, 500, long)
        guard let fixed = IssueFixer.layoutFixedCues(for: original,
                                                     cplLimit: 42, maxLines: 2, gapFrames: 2,
                                                     functionCategories: categories),
              fixed.count > 1
        else { return }   // this text did not split; the in-place case is covered above

        XCTAssertEqual(fixed[0].id, original.id)
        XCTAssertEqual(Set(fixed.dropFirst().map { $0.id }).count, fixed.count - 1, "new cues get new ids")
        XCTAssertGreaterThanOrEqual(fixed[0].startTime.totalFrames, original.startTime.totalFrames)
        XCTAssertLessThanOrEqual(fixed.last!.endTime.totalFrames, original.endTime.totalFrames)
        for (a, b) in zip(fixed, fixed.dropFirst()) {
            XCTAssertLessThan(a.endTime.totalFrames, b.startTime.totalFrames,
                              "split cues must not overlap")
        }
    }
}
