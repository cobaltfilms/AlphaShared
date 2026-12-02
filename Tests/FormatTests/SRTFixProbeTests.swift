import XCTest
@testable import AlphaSubCore
@testable import AlphaSubLanguage
@testable import AlphaSubFormats

/// Probe: lint a long real-world French SRT (a private sample, skipped without
/// it) and print every layout issue to the test
/// log, then run the fix and show which cues the fix actually rewrote
/// (vs. dismissed because the rewrap was a no-op).
final class SRTFixProbeTests: XCTestCase {

    func testProbeLongRealFile() throws {
        let data = try Data(contentsOf: PrivateFixtures.requireSample("long_FR.srt"))
        let tracks = try SRTImporter.import(data)
        let track = tracks[0]
        let fnWords = SubtitleLinter.functionWords(for: "fr")
        let profile = SubtitleProfile.default(for: "fr")
        let thresholds = LintThresholds(
            profile: profile,
            frameRate: track.subtitles.first?.startTime.frameRate ?? .fps25,
            cpsLimit: profile.cpsLimit(for: .adult))
        let issues = SubtitleLinter.lint(
            subtitles: track.subtitles, trackIndex: 0,
            thresholds: thresholds, languageTag: "fr", profile: profile)
        let layoutCats: Set<CueIssue.Category> = [.lineLength, .lineCount, .balance, .weakBreak, .orphan]
        let layoutIssues = issues.filter { layoutCats.contains($0.category) }

        print("=== \(layoutIssues.count) layout issues on \(track.subtitles.count) cues ===")
        for issue in layoutIssues {
            guard let sub = track.subtitles.first(where: { $0.id == issue.subtitleID }) else { continue }
            let lines = sub.plainText.split(separator: "\n").map(String.init)
            let fixed = LineWrapper.rewrap(
                sub.plainText, cplLimit: 42, maxLines: 2, functionCategories: fnWords)
            let outcome: String
            if fixed == sub.plainText {
                outcome = "[NO-OP rewrap → issue stays in panel + banner explains why]"
            } else {
                outcome = "[FIX would change text]"
            }
            print("""
            Cue \(issue.cueNumber) [\(issue.category.label)]: \(issue.message)
              BEFORE: \(sub.plainText)
              AFTER : \(fixed) \(outcome)
              LINES : \(lines.count) (cpl=\(lines.map(\.count).max() ?? 0))
            """)
        }

        // Sanity: when the rewrap can't improve a cue (genuine but
        // syntactically-unfixable imbalance like the 17/36 cue), the fix
        // is a no-op. The Issues panel should KEEP that issue so the
        // user can edit it manually — the bug fixed in 0.6.5 was that
        // the issue was silently dismissed and the user perceived
        // "the Fix button does nothing".
        let noOpFixes = layoutIssues.filter { issue in
            guard let sub = track.subtitles.first(where: { $0.id == issue.subtitleID }) else { return false }
            let fixed = LineWrapper.rewrap(
                sub.plainText, cplLimit: 42, maxLines: 2, functionCategories: fnWords)
            return fixed == sub.plainText
        }
        print("=== Fix button would leave \(noOpFixes.count) flagged cues untouched (manual edit needed) ===")
        XCTAssertGreaterThan(noOpFixes.count, 0,
            "the real file should have at least one syntactically-unfixable cue that proves the no-op path exists")
    }
}
