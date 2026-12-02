import Foundation
import AlphaSubCore

// MARK: - Subtitle-vs-composition timecode validation
//
// Cross-checks a subtitle track against the imported DCP before export:
// frame-rate mismatches are fatal (a 25 fps track against a 24 fps DCP
// plays visibly out of sync and servers reject the edit-rate clash); cues
// outside the composition are warnings (they'd silently drop or clip).

public enum DCPTimecodeValidator {

    /// Which application's menus the findings point at. The two that say how
    /// to fix something name a command, and AlphaSUB's Timing menu does not
    /// exist in AlphaDCP — its export window was telling operators to use
    /// "Timing ▸ Offset". Set once at launch; AlphaSUB is the default.
    public enum Host: Sendable { case alphaSub, alphaDCP }
    nonisolated(unsafe) public static var host: Host = .alphaSub

    public struct Finding: Identifiable, Hashable {
        public enum Severity: Hashable { case error, warning }
        public let id = UUID()
        public let severity: Severity
        public let message: String
    }

    public static func validate(track: Track, composition: DCPComposition) -> [Finding] {
        var findings: [Finding] = []
        guard !track.subtitles.isEmpty else { return findings }

        // 1. Frame-rate vs composition edit rate — fatal on mismatch.
        let trackRate = track.effectiveFrameRate(default: .fps24)
        if abs(trackRate.value - composition.editRate) > 0.01 {
            findings.append(Finding(
                severity: .error,
                message: host == .alphaDCP
                    ? String(localized: "Subtitle track is \(trackRate.rawValue) fps but the DCP runs at \(Int(composition.editRate)) fps. Convert the track frame rate before export: right-click the subtitle in the Assets, choose Edit in AlphaSUB…, and use Timing ▸ Change Track Frame Rate there.")
                    : String(localized: "Subtitle track is \(trackRate.rawValue) fps but the DCP runs at \(Int(composition.editRate)) fps. Convert the track frame rate before export (Timing ▸ Change Track Frame Rate).")))
        }

        // 2. Cues outside their time domain — dropped/clipped at export. A
        // reel-local track (multi-reel editing model) is checked against its
        // OWN reel's duration; composition-time tracks against the whole
        // composition.
        //
        // Which it is comes from `ReelTimebase`, the one place that decides —
        // asking the `dcp_reel_local` metadata here instead meant this measured
        // a handed-over reel track against the whole feature (never flagging an
        // overrun) while the timeline drew it inside its reel.
        let totalSeconds: Double
        if ReelTimebase.isReelLocal(track, in: [composition]),
           let assignment = ReelTimebase.assignment(for: track, in: [composition]) {
            totalSeconds = Double(composition.reels[assignment.reelIndex].durationEditUnits)
                / composition.editRate
        } else {
            totalSeconds = Double(composition.reels.map(\.durationEditUnits).reduce(0, +))
                / composition.editRate
        }
        let beyond = track.subtitles.filter { $0.startTime.seconds >= totalSeconds }
        if !beyond.isEmpty {
            findings.append(Finding(
                severity: .warning,
                message: String(localized: "\(beyond.count) cue(s) start after the DCP ends (\(formatTC(totalSeconds, rate: composition.editRate))) and would be dropped. First: “\(String(beyond[0].plainText.prefix(28)))”.")))
        }
        let clipped = track.subtitles.filter {
            $0.startTime.seconds < totalSeconds && $0.endTime.seconds > totalSeconds
        }
        if !clipped.isEmpty {
            findings.append(Finding(
                severity: .warning,
                message: String(localized: "\(clipped.count) cue(s) run past the end of the DCP and will be clipped.")))
        }

        // 3. Negative times (offset mishaps).
        if track.subtitles.contains(where: { $0.startTime.totalFrames < 0 }) {
            findings.append(Finding(
                severity: .error,
                message: String(localized: "The track contains cues with negative timecodes.")))
        }

        // 4. First cue far into the program is usually an offset mistake for
        //    a track authored against a 1-hour-based reference.
        if let first = track.subtitles.map({ $0.startTime.seconds }).min(),
           first >= 3600 - 1, totalSeconds < 3600 {
            findings.append(Finding(
                severity: .warning,
                message: host == .alphaDCP
                    ? String(localized: "The first cue starts at \(formatTC(first, rate: composition.editRate)) — the track looks 1-hour-based while the DCP timeline starts at 00:00:00:00. Right-click the subtitle in the Assets and choose Rebase Timecode to 00:00:00:00.")
                    : String(localized: "The first cue starts at \(formatTC(first, rate: composition.editRate)) — the track looks 1-hour-based while the DCP timeline starts at 00:00:00:00. Offset the track before export (Timing ▸ Offset)?")))
        }

        return findings
    }

    private static func formatTC(_ seconds: Double, rate: Double) -> String {
        let totalFrames = Int((seconds * rate).rounded())
        let fps = Int(rate.rounded())
        let f = totalFrames % fps
        let s = (totalFrames / fps) % 60
        let m = (totalFrames / (fps * 60)) % 60
        let h = totalFrames / (fps * 3600)
        return String(format: "%02d:%02d:%02d:%02d", h, m, s, f)
    }
}
