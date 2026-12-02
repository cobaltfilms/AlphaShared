import XCTest
@testable import AlphaSubLanguage
import AlphaSubCore

/// Lint a long real-world French SRT (a private sample, skipped without it) with
/// the ATAA-cinema French profile and dump every issue. Used as a manual probe
/// to find false positives; the assertions are intentionally lenient.
final class SRTLintRunnerTests: XCTestCase {

    func testLintLongRealSampleAndDump() throws {
        let url = try PrivateFixtures.requireSample("long_FR.srt")
        let raw = try String(contentsOf: url, encoding: .utf8)
        let subtitles = parseSRT(raw)
        let profile = SubtitleProfile.default(for: "fr", context: .cinema)
        let frameRate: FrameRate = .fps25
        let thresholds = LintThresholds(profile: profile, frameRate: frameRate)
        let issues = SubtitleLinter.lint(
            subtitles: subtitles, trackIndex: 0,
            thresholds: thresholds, languageTag: "fr", profile: profile)

        print("--- long real sample lint ---")
        print("Cues: \(subtitles.count)  Issues: \(issues.count)")
        print("Profile: \(profile.openQuote) … \(profile.closeQuote)  CPL \(profile.maxCPL)  CPS \(profile.cpsMaxAdult)  min-dur \(profile.minDurationFrames)f @\(frameRate)")
        let byCue = Dictionary(grouping: issues, by: { $0.cueNumber }).sorted { $0.key < $1.key }
        for (cueNumber, cueIssues) in byCue {
            let sub = subtitles[cueNumber - 1]
            print("  Cue \(cueNumber):")
            for line in sub.plainText.components(separatedBy: "\n") {
                print("    | \(line)")
            }
            for issue in cueIssues {
                print("    ⚠ [\(issue.category.rawValue)] \(issue.message)")
            }
        }
        print("--- end ---")
    }

    /// Minimal SRT parser — enough for the probe.
    private func parseSRT(_ raw: String) -> [Subtitle] {
        let blocks = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
        var subs: [Subtitle] = []
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            guard lines.count >= 3 else { continue }
            // lines[0] is the cue number, lines[1] is the timecode, lines[2..] is text
            let timecodeLine = lines[1]
            let text = lines.dropFirst(2).joined(separator: "\n")
            let (startSec, endSec) = parseTimecodeLine(timecodeLine)
            let start = Timecode.fromSeconds(startSec, frameRate: .fps25)
            let end = Timecode.fromSeconds(endSec, frameRate: .fps25)
            subs.append(Subtitle(
                id: UUID(),
                startTime: start, endTime: end,
                textBlocks: [TextBlock(plainText: text)]))
        }
        return subs
    }

    private func parseTimecodeLine(_ s: String) -> (Double, Double) {
        // "00:00:05,849 --> 00:00:08,143"
        let parts = s.components(separatedBy: "-->")
        guard parts.count == 2 else { return (0, 0) }
        return (parseSRTTime(parts[0]), parseSRTTime(parts[1]))
    }

    private func parseSRTTime(_ s: String) -> Double {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        let parts = trimmed.components(separatedBy: ":")
        guard parts.count == 3 else { return 0 }
        let h = Double(parts[0]) ?? 0
        let m = Double(parts[1]) ?? 0
        let sec = Double(parts[2]) ?? 0
        return h * 3600 + m * 60 + sec
    }
}
