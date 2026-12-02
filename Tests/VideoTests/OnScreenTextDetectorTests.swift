import XCTest
import CoreGraphics
@testable import AlphaSubVideo
import AlphaSubCore

/// Unit tests for the pure event-building logic of the on-screen text
/// detector (synthetic OCR samples — no video, no Vision) and for the pure
/// event → forced-cue mapping.
final class OnScreenTextDetectorTests: XCTestCase {

    private typealias Sample = (time: Double, texts: [OnScreenTextDetector.RecognizedText])

    /// A recognition centered in the safe middle of the frame by default.
    private func rt(_ string: String,
                    confidence: Double = 0.9,
                    box: CGRect = CGRect(x: 0.3, y: 0.4, width: 0.4, height: 0.08))
    -> OnScreenTextDetector.RecognizedText {
        OnScreenTextDetector.RecognizedText(string: string, confidence: confidence, boundingBox: box)
    }

    // MARK: - Event building

    /// Jittery OCR readings of the same sign across consecutive samples form
    /// ONE event whose in/out spans the samples (padded by half an interval),
    /// and whose text is the highest-confidence reading.
    func testJitteryReadingsFormOneEvent() {
        let samples: [Sample] = [
            (0.0, [rt("BOULANGERIE ST. MICHEL", confidence: 0.95)]),
            (0.5, [rt("B0ULANGERIE ST. MICHEL", confidence: 0.80)]),  // O → 0 jitter
            (1.0, [rt("BOULANGERIE ST MICHEL", confidence: 0.85)]),   // dropped period
            (1.5, []),
            (2.0, []),
        ]
        let events = OnScreenTextDetector.events(from: samples)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].text, "BOULANGERIE ST. MICHEL")
        XCTAssertEqual(events[0].startSeconds, 0.0, accuracy: 1e-9)   // clamped to 0
        XCTAssertEqual(events[0].endSeconds, 1.25, accuracy: 1e-9)    // 1.0 + half interval
        XCTAssertEqual(events[0].confidence, (0.95 + 0.80 + 0.85) / 3, accuracy: 1e-9)
    }

    /// Two different texts visible over the same samples yield two events.
    func testDistinctTextsFormSeparateEvents() {
        let top = CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.08)
        let samples: [Sample] = [
            (0.0, [rt("MAIN STREET"), rt("POLICE STATION", box: top)]),
            (0.5, [rt("MAIN STREET"), rt("POLICE STATION", box: top)]),
            (1.0, []),
        ]
        let events = OnScreenTextDetector.events(from: samples)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(Set(events.map(\.text)), ["MAIN STREET", "POLICE STATION"])
    }

    /// A text seen in only one sample (a false positive, a flash) is dropped.
    func testSingleSampleTextDropped() {
        let samples: [Sample] = [
            (0.0, []),
            (0.5, [rt("GHOST")]),
            (1.0, []),
            (1.5, []),
        ]
        XCTAssertTrue(OnScreenTextDetector.events(from: samples).isEmpty)
    }

    /// The text may be missed for one sample (OCR flicker) without splitting
    /// the event.
    func testOneMissedSampleDoesNotSplitEvent() {
        let samples: [Sample] = [
            (0.0, [rt("EXIT 42")]),
            (0.5, []),                 // flicker
            (1.0, [rt("EXIT 42")]),
            (1.5, []),
            (2.0, []),
        ]
        let events = OnScreenTextDetector.events(from: samples)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].startSeconds, 0.0, accuracy: 1e-9)
        XCTAssertEqual(events[0].endSeconds, 1.25, accuracy: 1e-9)
    }

    /// Text centered in the bottom fifth of the frame (burned-in subs,
    /// credits) is skipped by default, and kept when the flag is off.
    func testLowerRegionFiltering() {
        let lowBox = CGRect(x: 0.3, y: 0.84, width: 0.4, height: 0.06)  // midY 0.87
        let samples: [Sample] = [
            (0.0, [rt("BURNED-IN SUBTITLE", box: lowBox)]),
            (0.5, [rt("BURNED-IN SUBTITLE", box: lowBox)]),
        ]
        XCTAssertTrue(OnScreenTextDetector.events(from: samples).isEmpty)

        var keepAll = OnScreenTextDetector.Tuning()
        keepAll.skipLowerRegion = false
        XCTAssertEqual(OnScreenTextDetector.events(from: samples, tuning: keepAll).count, 1)
    }

    /// Sub-threshold recognitions never seed events: too short or too
    /// low-confidence.
    func testShortAndLowConfidenceTextDropped() {
        let samples: [Sample] = [
            (0.0, [rt("A"), rt("MUMBLE", confidence: 0.2)]),
            (0.5, [rt("A"), rt("MUMBLE", confidence: 0.2)]),
        ]
        XCTAssertTrue(OnScreenTextDetector.events(from: samples).isEmpty)
    }

    /// The event's bounding box is the union of the per-sample boxes.
    func testBoundingBoxUnion() {
        let a = CGRect(x: 0.2, y: 0.1, width: 0.2, height: 0.05)
        let b = CGRect(x: 0.25, y: 0.12, width: 0.3, height: 0.05)
        let samples: [Sample] = [
            (0.0, [rt("HOTEL", box: a)]),
            (0.5, [rt("HOTEL", box: b)]),
        ]
        let events = OnScreenTextDetector.events(from: samples)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].boundingBox, a.union(b))
    }

    /// Overlapping events with matching (jitter-tolerant) text merge into
    /// one, even when a different event sits between them.
    func testMergeOverlappingDuplicates() {
        let box = CGRect(x: 0.3, y: 0.4, width: 0.4, height: 0.08)
        let dup1 = OnScreenTextEvent(text: "GARE DE LYON", startSeconds: 0, endSeconds: 2,
                                     boundingBox: box, confidence: 0.8)
        let other = OnScreenTextEvent(text: "SORTIE", startSeconds: 1, endSeconds: 3,
                                      boundingBox: box, confidence: 0.9)
        let dup2 = OnScreenTextEvent(text: "GARE DE LY0N", startSeconds: 1.5, endSeconds: 4,
                                     boundingBox: box, confidence: 0.85)
        let merged = OnScreenTextDetector.mergeOverlappingDuplicates([dup1, other, dup2])
        XCTAssertEqual(merged.count, 2)
        let gare = merged.first { $0.text.hasPrefix("GARE") }
        XCTAssertNotNil(gare)
        XCTAssertEqual(gare?.startSeconds ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(gare?.endSeconds ?? -1, 4, accuracy: 1e-9)
        XCTAssertEqual(gare?.confidence ?? -1, 0.85, accuracy: 1e-9)
    }

    /// Non-overlapping occurrences of the same text stay separate events
    /// (the sign appears twice in the film).
    func testNonOverlappingSameTextStaysSeparate() {
        let samples: [Sample] = [
            (0.0, [rt("TAXI")]),
            (0.5, [rt("TAXI")]),
            (1.0, []), (1.5, []), (2.0, []),
            (2.5, [rt("TAXI")]),
            (3.0, [rt("TAXI")]),
        ]
        XCTAssertEqual(OnScreenTextDetector.events(from: samples).count, 2)
    }

    func testEmptyInput() {
        XCTAssertTrue(OnScreenTextDetector.events(from: []).isEmpty)
    }

    // MARK: - Normalization + similarity

    func testCleanedTextCollapsesWhitespace() {
        XCTAssertEqual(OnScreenTextDetector.cleanedText("  RUE\n DE   RIVOLI \t"), "RUE DE RIVOLI")
    }

    func testSimilarKeysToleratesJitterButNotDifferentText() {
        XCTAssertTrue(OnScreenTextDetector.similarKeys("MAIN STREET", "MA1N STREET"))
        XCTAssertTrue(OnScreenTextDetector.similarKeys("BAKERY", "BAKERY"))
        // Prefix tolerance: trailing characters lost as the text fades out.
        XCTAssertTrue(OnScreenTextDetector.similarKeys("POLICE STATION", "POLICE STATI"))
        XCTAssertFalse(OnScreenTextDetector.similarKeys("MAIN STREET", "POLICE STATION"))
        XCTAssertFalse(OnScreenTextDetector.similarKeys("NO", "GO GO GO"))
    }

    func testLevenshtein() {
        XCTAssertEqual(OnScreenTextDetector.levenshtein("kitten", "sitting"), 3)
        XCTAssertEqual(OnScreenTextDetector.levenshtein("", "abc"), 3)
        XCTAssertEqual(OnScreenTextDetector.levenshtein("same", "same"), 0)
    }

    // MARK: - Forced-cue mapping (pure)

    private func event(_ text: String, start: Double, end: Double,
                       box: CGRect = CGRect(x: 0.3, y: 0.4, width: 0.4, height: 0.08))
    -> OnScreenTextEvent {
        OnScreenTextEvent(text: text, startSeconds: start, endSeconds: end,
                          boundingBox: box, confidence: 0.9)
    }

    private func forcedCue(_ text: String, start: Double, end: Double) -> Subtitle {
        Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps25),
                 endTime: Timecode.fromSeconds(end, frameRate: .fps25),
                 textBlocks: [TextBlock(plainText: text)],
                 isForced: true)
    }

    func testMakeCueBasics() {
        let cue = ForcedNarrativeCueBuilder.makeCue(
            from: event("PIZZERIA NAPOLI", start: 10, end: 13),
            frameRate: .fps25, minDurationSeconds: 1.0)
        XCTAssertTrue(cue.isForced)
        XCTAssertFalse(cue.isAI)   // stable Vision feature, not a beta AI one
        XCTAssertEqual(cue.plainText, "PIZZERIA NAPOLI")
        XCTAssertEqual(cue.startTime.seconds, 10, accuracy: 0.03)
        XCTAssertEqual(cue.endTime.seconds, 13, accuracy: 0.03)
        XCTAssertEqual(cue.verticalPosition, .safeArea(.bottom))
        XCTAssertFalse(cue.useCustomPosition)
    }

    /// Events shorter than the display-settings minimum get extended to it.
    func testMakeCueClampsToMinimumDuration() {
        let cue = ForcedNarrativeCueBuilder.makeCue(
            from: event("STOP", start: 5.0, end: 5.4),
            frameRate: .fps25, minDurationSeconds: 1.0)
        XCTAssertEqual(cue.endTime.seconds - cue.startTime.seconds, 1.0, accuracy: 0.05)
    }

    /// Text in the top third of the picture proposes a top-positioned cue.
    func testMakeCueSuggestsTopPositionForTopThirdText() {
        let topBox = CGRect(x: 0.3, y: 0.05, width: 0.4, height: 0.1)  // midY 0.1
        let cue = ForcedNarrativeCueBuilder.makeCue(
            from: event("BREAKING NEWS", start: 0, end: 3, box: topBox),
            frameRate: .fps25, minDurationSeconds: 1.0)
        XCTAssertEqual(cue.verticalPosition, .safeArea(.top))
        XCTAssertTrue(cue.useCustomPosition)
        XCTAssertTrue(ForcedNarrativeCueBuilder.suggestsTopPosition(boundingBox: topBox))
    }

    /// The timeline's timecode origin shifts the cue's absolute timecodes.
    func testMakeCueAppliesTimecodeOffset() {
        let cue = ForcedNarrativeCueBuilder.makeCue(
            from: event("HOTEL", start: 10, end: 12),
            frameRate: .fps25, minDurationSeconds: 1.0, timecodeOffset: 3600)
        XCTAssertEqual(cue.startTime.seconds, 3610, accuracy: 0.03)
    }

    /// Multi-line edited text maps to one TextBlock per line (the model
    /// invariant the exporters rely on).
    func testMakeCueSplitsEditedTextIntoBlocks() {
        let cue = ForcedNarrativeCueBuilder.makeCue(
            from: event("X", start: 0, end: 2), text: "LINE ONE\nLINE TWO",
            frameRate: .fps25, minDurationSeconds: 1.0)
        XCTAssertEqual(cue.textBlocks.count, 2)
        XCTAssertEqual(cue.textBlocks[0].plainText, "LINE ONE")
        XCTAssertEqual(cue.textBlocks[1].plainText, "LINE TWO")
    }

    /// "Already covered": an existing forced cue with matching text in an
    /// overlapping time range.
    func testIsCoveredMatchesExistingForcedCue() {
        let existing = [forcedCue("CAFE DU NORD", start: 10, end: 12)]
        XCTAssertTrue(ForcedNarrativeCueBuilder.isCovered(
            event("Café du Nord", start: 10.5, end: 11.5), byForcedCuesIn: existing))
        // Same text, no time overlap → not covered.
        XCTAssertFalse(ForcedNarrativeCueBuilder.isCovered(
            event("Café du Nord", start: 20, end: 22), byForcedCuesIn: existing))
        // Overlapping but different text → not covered (it's a conflict).
        XCTAssertFalse(ForcedNarrativeCueBuilder.isCovered(
            event("BOULANGERIE", start: 10.5, end: 11.5), byForcedCuesIn: existing))
    }

    /// A non-forced cue never covers or conflicts — only forced cues count.
    func testNonForcedCuesIgnored() {
        var dialogue = forcedCue("CAFE DU NORD", start: 10, end: 12)
        dialogue.isForced = false
        XCTAssertFalse(ForcedNarrativeCueBuilder.isCovered(
            event("CAFE DU NORD", start: 10.5, end: 11.5), byForcedCuesIn: [dialogue]))
        XCTAssertFalse(ForcedNarrativeCueBuilder.overlapsAnyForcedCue(
            event("ANYTHING", start: 10.5, end: 11.5), in: [dialogue]))
    }

    func testOverlapsAnyForcedCue() {
        let existing = [forcedCue("OLD SIGN", start: 10, end: 12)]
        XCTAssertTrue(ForcedNarrativeCueBuilder.overlapsAnyForcedCue(
            event("NEW SIGN", start: 11, end: 14), in: existing))
        XCTAssertFalse(ForcedNarrativeCueBuilder.overlapsAnyForcedCue(
            event("NEW SIGN", start: 12.5, end: 14), in: existing))
        // The timecode offset shifts the event into/out of overlap.
        XCTAssertTrue(ForcedNarrativeCueBuilder.overlapsAnyForcedCue(
            event("NEW SIGN", start: 1, end: 4), in: existing, timecodeOffset: 10))
    }

    // MARK: - Frame-size helper

    func testDecodedFrameSizeCapsLongestSideAndStaysEven() {
        let (w, h) = OnScreenTextDetector.decodedFrameSize(
            for: CGSize(width: 3840, height: 2160), maxDimension: 1024)
        XCTAssertEqual(w, 1024)
        XCTAssertEqual(h, 576)
        // Smaller-than-cap video is not upscaled.
        let (w2, h2) = OnScreenTextDetector.decodedFrameSize(
            for: CGSize(width: 640, height: 360), maxDimension: 1024)
        XCTAssertEqual(w2, 640)
        XCTAssertEqual(h2, 360)
        // Degenerate size falls back to a sane default.
        let (w3, h3) = OnScreenTextDetector.decodedFrameSize(
            for: .zero, maxDimension: 1024)
        XCTAssertGreaterThan(w3, 0)
        XCTAssertGreaterThan(h3, 0)
    }
}
