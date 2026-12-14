import Foundation
import AlphaSubCore

/// The synthetic material `DCPExportGoldenTests` pins the exporters with.
///
/// One synthetic track that walks every branch of the DCP exporters' line
/// placement: cues hung from the track default with one, two and three
/// lines; safe-area top and centre; percentages; teletext rows and line
/// shifts; lines placed one by one; a cue partly placed (a line typed into an
/// imported cue); left and right speakers; styled and coloured runs.
enum DCPGoldenTrack {
    static func tc(_ frames: Int64) -> Timecode { Timecode(totalFrames: frames, frameRate: .fps24) }

    static func cue(_ n: Int64, _ lines: [String], vertical: VerticalPosition? = nil,
                    horizontal: HorizontalPosition = .centered,
                    alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: tc(n * 100), endTime: tc(n * 100 + 72),
                 textBlocks: lines.map { TextBlock(plainText: $0) },
                 verticalPosition: vertical ?? .safeArea(.bottom), horizontalPosition: horizontal,
                 alignment: alignment, useCustomPosition: vertical != nil)
    }

    static func placed(_ n: Int64, _ lines: [(String, Double?, HorizontalPosition?)],
                       cue vertical: VerticalPosition, alignment: TextAlignment = .center) -> Subtitle {
        Subtitle(startTime: tc(n * 100), endTime: tc(n * 100 + 72),
                 textBlocks: lines.map {
                     TextBlock(plainText: $0.0, verticalPosition: $0.1.map { .percentage($0) },
                               horizontalPosition: $0.2)
                 },
                 verticalPosition: vertical, horizontalPosition: .centered,
                 alignment: alignment, useCustomPosition: true)
    }

    static func track() -> Track {
        var styled = cue(16, ["placeholder"])
        styled.textBlocks = [TextBlock(segments: [
            TextSegment(text: "Plain, ", style: []),
            TextSegment(text: "italic", style: .italic),
            TextSegment(text: " & ", style: []),
            TextSegment(text: "bold <b>", style: .bold),
            TextSegment(text: " underlined", style: .underline),
        ])]
        let subs: [Subtitle] = [
            cue(1, ["One line from the default"]),
            cue(2, ["Two lines from the default", "second line"]),
            cue(3, ["Three lines from the default", "second line", "third line"]),
            cue(4, ["Top, one line"], vertical: .safeArea(.top)),
            cue(5, ["Top, three lines", "second line", "third line"], vertical: .safeArea(.top)),
            cue(6, ["Centre, one line"], vertical: .safeArea(.center)),
            cue(7, ["Centre, two lines", "second line"], vertical: .safeArea(.center)),
            cue(8, ["Percentage 20, one line"], vertical: .percentage(20)),
            cue(9, ["Percentage 97.5, three lines", "second line", "third line"], vertical: .percentage(97.5)),
            cue(10, ["Percentage 0.4, one line"], vertical: .percentage(0.4)),
            cue(11, ["Row 5, two lines", "second line"], vertical: .row(5)),
            cue(12, ["Line shift 2, two lines", "second line"], vertical: .lineShift(2)),
            cue(13, ["Bottom, left", "second line"], vertical: .safeArea(.bottom),
                horizontal: .leftAligned, alignment: .left),
            cue(14, ["Bottom, at 30 % from the left, right-aligned"], vertical: .safeArea(.bottom),
                horizontal: .percentage(30), alignment: .right),
            placed(15, [("Placed at 14.5", 14.5, .centered), ("Placed at 8", 8, .centered)],
                   cue: .percentage(8)),
            styled,
            placed(17, [("Speaker one", 8, .percentage(10)), ("Speaker two", 8, .percentage(90))],
                   cue: .percentage(8)),
            // A line typed into a cue that came from a DCP: the first line is
            // placed, the second hangs from the cue, at the same height.
            placed(18, [("Imported line", 8, .centered), ("Typed line", nil, nil)], cue: .percentage(8)),
            placed(19, [("Imported 53", 53, .centered), ("Imported 47", 47, .centered),
                        ("Typed third line", nil, nil)], cue: .percentage(47)),
            cue(20, [""]),
            cue(21, ["One block\nwith a line break in it"]),
        ]
        return Track(name: "A Quiet Sea", subtitles: subs)
    }

    /// The option sets the exports are pinned under.
    static func optionSets() -> [(name: String, options: ExportOptions?)] {
        var settings = ExportOptions()
        settings.extra[DCPPositionSource.optionKey] = DCPPositionSource.settings.rawValue
        settings.vPosition = 10
        settings.lineHeight = 6
        var tuned = ExportOptions()
        tuned.vPosition = 12.5
        tuned.lineHeight = 5.5
        tuned.fontSize = 47.6
        tuned.boldFont = true
        return [("defaults", nil), ("from settings", settings), ("tuned", tuned)]
    }

    /// A track whose default is a percentage, as the DCP Subtitle Settings
    /// sheet stores it.
    static func percentageDefaultTrack() -> Track {
        var t = track()
        t.defaultVerticalPosition = .percentage(11)
        t.defaultHorizontalPosition = .centered
        return t
    }

    /// An export with the two values that change at every run made constant.
    static func normalised(_ data: Data) -> String {
        var s = String(decoding: data, as: UTF8.self)
        for (open, close) in [("<Id>", "</Id>"), ("<IssueDate>", "</IssueDate>"),
                              ("<SubtitleID>", "</SubtitleID>")] {
            if let a = s.range(of: open), let b = s.range(of: close, range: a.upperBound..<s.endIndex) {
                s.replaceSubrange(a.upperBound..<b.lowerBound, with: "…")
            }
        }
        return s
    }
}
