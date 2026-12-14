import Foundation
import AlphaSubCore

/// Where the two DCP exporters put each line of a cue: the attribute values
/// of every `<Text>`, decided in one place.
///
/// `DCPSMPTEExporter` and `DCPInterOpExporter` each used to hold this; it is
/// here, moved and not rewritten, so the on-screen overlap check
/// (`SubtitleOverlapCheck`) can ask where a line *will be written* by calling
/// the very code that writes it. Nothing a file contains changes with the
/// move — `DCPExportGoldenTests` pins both formats.
///
/// It is public for the same reason: an app that needs to know where an
/// export will put a cue — a dry run, a count of the cues a change would
/// move — asks here and does not keep a copy of the arithmetic, which goes
/// stale the day a placement rule is corrected.
///
///     let lines = DCPWrittenPlacement.lines(of: cue, in: track, dialect: .smpte)
///     // lines[0].valign, .vposition, .halign, .hposition — as in the file
///
/// `lines(of:in:options:dialect:)` and `lines(of:in:settings:dialect:)` are
/// the entry points, and the two exporters write every `<Text>` from the
/// second: what they return is what the file says
/// (`DCPWrittenPlacementTests` holds them against both writers' output).
/// The numbers will change when a placement rule does — that is the point
/// of asking; the names and their meaning are what stays.
public enum DCPWrittenPlacement {

    /// The two subtitle documents a DCP can carry: ST 428-7 (`Valign`,
    /// `Vposition`…) and InterOp, CineCanvas (`VAlign`, `VPosition`…). The
    /// values are placed by the same rules but for a few cases, so always
    /// ask for the dialect that will be written.
    public enum Dialect: Equatable, CaseIterable, Sendable { case smpte, interop }

    /// What a stack of lines steps by when the export has no line height
    /// of its own, in percent of the picture height.
    public static let defaultLineHeight = 7.0

    /// The track-wide numbers both exporters place by, as they take them
    /// from the track and from the export's options.
    public struct Settings: Equatable {
        /// The baseline line for safe-area stacking, as a percentage up from
        /// the bottom edge: the explicit export option, then the track's
        /// default vertical position (set via the DCP Subtitle Settings sheet
        /// — stored as `.percentage` with 0 = bottom, 100 = top, the same
        /// convention), then 8.0.
        public var baseVPosition: Double
        /// What a stack of lines steps by, in percent of the picture
        /// height: the export option, else 7.0.
        public var lineHeight: Double
        /// "From these settings": the dialog's layout replaces every cue's.
        public var placeFromSettings: Bool
        /// What lines of this track stack by: the gap its own cues use, when
        /// they state one (a DCP import does), else this export's line height.
        public var stackSpacing: Double

        /// The settings an export of `track` with `options` places by;
        /// `nil` is an export with no option set, as from a file menu that
        /// shows no dialog.
        public init(track: Track, options: ExportOptions? = nil) {
            let opts = options ?? ExportOptions()
            baseVPosition = {
                if let v = opts.vPosition { return v }
                if case .percentage(let pct) = track.defaultVerticalPosition {
                    return max(0.0, min(100.0, pct))
                }
                return 8.0
            }()
            lineHeight = opts.lineHeight ?? DCPWrittenPlacement.defaultLineHeight
            placeFromSettings = DCPPositionSource(opts) == .settings
            stackSpacing = LayoutConsensus.lineSpacing(of: track.subtitles) ?? lineHeight
        }
    }

    /// One `<Text>` as it is written: the line and its four position
    /// attributes, formatted — the very strings of the file.
    public struct Line: Equatable {
        /// The line of the cue this is, with its text and styling. Its own
        /// `verticalPosition` is not necessarily where it is written: see
        /// `ownsPosition`.
        public let block: TextBlock
        /// `Valign` (`VAlign` in InterOp): "top", "center" or "bottom".
        public let valign: String
        /// `Vposition` (`VPosition`), in percent of the picture height from
        /// the `valign` edge — for "center", down from the centre.
        public let vposition: String
        /// `Halign` (`HAlign`): "left", "center" or "right".
        public let halign: String
        /// `Hposition` (`HPosition`), in percent of the picture width from
        /// the `halign` edge.
        public let hposition: String
        /// Whether the line kept a position of its own. When it did not, the
        /// exporter placed it from `cueVertical`, the cue's position (or the
        /// track's). Neither is written: they are here for the overlap
        /// check, which has to tell lines the exporter left at one height
        /// from lines someone put there.
        public let ownsPosition: Bool
        public let cueVertical: VerticalPosition

        /// `vposition` as a number. Two lines are at one height when their
        /// `valign` and this are equal: the text can differ where the
        /// height does not ("-0.0" and "0.0").
        public var vpositionValue: Double { Double(vposition) ?? 0 }
        /// `hposition` as a number.
        public var hpositionValue: Double { Double(hposition) ?? 0 }
    }

    /// The lines of `sub` as an export of `track` with `options` writes
    /// them in `dialect`, in the order they are written. `options` is what
    /// the export will be given (`nil`: none set); the track is the one the
    /// cue is in, for its default position and the spacing of its stacks.
    public static func lines(of sub: Subtitle, in track: Track, options: ExportOptions? = nil,
                             dialect: Dialect) -> [Line] {
        lines(of: sub, in: track, settings: Settings(track: track, options: options), dialect: dialect)
    }

    /// The lines of `sub` in the order they are written, each with the
    /// attributes the exporter of `dialect` gives it. The function both
    /// exporters call for every cue; make `settings` once per track.
    public static func lines(of sub: Subtitle, in track: Track, settings: Settings, dialect: Dialect) -> [Line] {
        let baseVPosition = settings.baseVPosition
        let lineHeight = settings.lineHeight
        let placeFromSettings = settings.placeFromSettings
        // Where each cue's placement comes from.
        //
        // "As authored" defers to the cue: a custom position set in the
        // editor, or one that came in with an imported file, wins — which
        // is right for a track someone has spotted by hand.
        //
        // It is also why the V position in this dialog could look broken.
        // A cue carrying `.percentage` ignores the dialog entirely, and the
        // DCP Subtitle Settings sheet writes the track default as
        // `.percentage` too — so once that sheet had been opened, the
        // dialog's V position had no effect on anything, with nothing on
        // screen to say so. "From these settings" is the way back: it
        // replaces every cue's placement with the layout below.
        let effective = placeFromSettings
            ? (vertical: VerticalPosition.percentage(baseVPosition),
               horizontal: track.defaultHorizontalPosition,
               alignment: track.defaultAlignment)
            : track.effectivePosition(for: sub)

        // A line with no position of its own takes the cue's. Where that is
        // also where a placed line of the same cue sits, the two would be
        // written on one Vposition — a delivered package with two lines
        // drawn over each other (AlphaSUB #81, a line added by hand to a
        // cue that came from a DCP). Such a cue is placed again, whole.
        let blocks = InlineStyling.completingLinePositions(sub.textBlocks, cueVertical: effective.vertical,
                                                           lineSpacing: settings.stackSpacing)
        return blocks.enumerated().map { (blockIdx, block) in
            // A line that arrived with its own position keeps it. DCP writes
            // Vposition on EVERY <Text>, so an imported cue already knows
            // where each of its lines belongs; recomputing them from the
            // cue's anchor plus a fixed line height silently rewrote the
            // file — lines authored 6 % apart were re-exported 7 % apart,
            // this exporter's default, and the delivered package no longer
            // matched what was authored. The reader has honoured per-line
            // positions all along; this is the writer catching up.
            //
            // "From these settings" is the one mode where the dialog's
            // layout is *meant* to replace what the lines carry, so it
            // still stacks from the base by `lineHeight`.
            let ownsLine = !placeFromSettings && block.verticalPosition != nil
            let lineVertical = ownsLine ? block.verticalPosition! : effective.vertical
            let lineHorizontal = (placeFromSettings ? nil : block.horizontalPosition) ?? effective.horizontal
            let vpos = ownsLine
                ? vposition(lineVertical, blockIndex: 0, totalBlocks: 1, baseVPosition: baseVPosition,
                            lineHeight: lineHeight, dialect: dialect)
                : vposition(effective.vertical, blockIndex: blockIdx, totalBlocks: blocks.count,
                            baseVPosition: baseVPosition, lineHeight: lineHeight, dialect: dialect)
            let placement = DCPHorizontal.attributes(horizontal: lineHorizontal, alignment: effective.alignment)
            return Line(block: block,
                        valign: valign(lineVertical),
                        vposition: vpos,
                        halign: placement.halign,
                        hposition: String(format: "%.1f", placement.hposition),
                        ownsPosition: ownsLine,
                        cueVertical: effective.vertical)
        }
    }

    /// `Valign` (`VAlign` in InterOp): the same word in both dialects.
    static func valign(_ pos: VerticalPosition) -> String {
        switch pos {
        case .safeArea(.top): return "top"
        case .safeArea(.center): return "center"
        // A teletext row is hung by its top, as the preview hangs it.
        case .row: return "top"
        default: return "bottom"
        }
    }

    static func vposition(_ pos: VerticalPosition, blockIndex: Int, totalBlocks: Int,
                          baseVPosition: Double, lineHeight: Double, dialect: Dialect) -> String {
        switch dialect {
        case .smpte:
            return smpteVPosition(pos, blockIndex: blockIndex, totalBlocks: totalBlocks,
                                  baseVPosition: baseVPosition, lineHeight: lineHeight)
        case .interop:
            return interopVPosition(pos, blockIndex: blockIndex, totalBlocks: totalBlocks,
                                    baseVPosition: baseVPosition, lineHeight: lineHeight)
        }
    }

    /// A cue at a teletext row, in either dialect (both count `Vposition` in
    /// percent of the picture height from the `Valign` edge): with
    /// `Valign="top"`, the top of the first line where the row begins on the
    /// preview's grid (`DCPOverlayGeometry.rowInsetFraction` — 24 rows, row 1
    /// at the top edge), and each further line one line height lower, as
    /// from the top position.
    ///
    /// The row number itself used to be written — as a percentage up from
    /// the BOTTOM, on every line, by the ST 428-7 writer (row 1, the top of
    /// a teletext page, landed at the bottom of the screen), and not at all
    /// by the InterOp writer, which wrote the base position.
    ///
    /// A block that does not fit under its row is moved up whole until its
    /// last line ends on the track's bottom margin, `baseVPosition` — where
    /// a line at the default bottom position is written
    /// (`DCPOverlayGeometry.rowBlockTopFraction`, which the preview draws
    /// from too): at the defaults two lines from row 23 are written 78.0
    /// and 85.0, not 91.7 and 98.7 with the second below the picture. Only
    /// a block taller than the room above the margin still runs down the
    /// picture, and stops at 100.
    ///
    /// Who places a row cue: the cue. Every cue of an STL import carries
    /// its own row, so a vertical position given to the TRACK (DCP Subtitle
    /// Settings) does not put them there — a track's position is for the
    /// cues that have none of their own (`Track.effectivePosition`). What
    /// it does for a row cue is set that margin: no block ends below the
    /// track's percentage. The one thing that replaces rows is "From these
    /// settings", which places every cue from the export's own layout.
    private static func rowVPosition(_ row: Int, blockIndex: Int, totalBlocks: Int,
                                     baseVPosition: Double, lineHeight: Double) -> String {
        let blockTop = 100 * DCPOverlayGeometry.rowBlockTopFraction(row, lines: totalBlocks,
                                                                    lineHeightFraction: lineHeight / 100,
                                                                    bottomMarginFraction: baseVPosition / 100)
        let top = blockTop + Double(blockIndex) * lineHeight
        return String(format: "%.1f", max(0.0, min(100.0, top)))
    }

    private static func smpteVPosition(_ pos: VerticalPosition, blockIndex: Int, totalBlocks: Int, baseVPosition: Double = 8.0, lineHeight: Double = 7.0) -> String {
        switch pos {
        case .percentage(let pct):
            // Our model: 0 = bottom, 100 = top. SMPTE 428-7 with Valign=bottom
            // counts up from the bottom edge — the same convention, so the
            // percentage exports verbatim (clamped to [1, 100]).
            // The stored percentage is the BASELINE (bottom-most) line; earlier
            // blocks stack upward by `lineHeight` so a multi-line custom-positioned
            // cue renders like a regular bottom-anchored cue (top line higher).
            let base = pct
            let vpos = base + Double(totalBlocks - 1 - blockIndex) * lineHeight
            return String(format: "%.1f", max(1.0, min(100.0, vpos)))
        case .row(let r):
            return rowVPosition(r, blockIndex: blockIndex, totalBlocks: totalBlocks, baseVPosition: baseVPosition, lineHeight: lineHeight)
        case .safeArea(.bottom):
            // The last line sits on the base and each line before it one
            // line height higher, for any number of lines. Only two lines
            // used to be stacked: a cue of three or more was written with
            // every line at the base, one over the other. One and two lines
            // are written exactly as they were.
            let linesBelow = totalBlocks - 1 - blockIndex
            return String(format: "%.1f", linesBelow > 0 ? baseVPosition + Double(linesBelow) * lineHeight
                                                         : baseVPosition)
        case .safeArea(.center):
            // ST 428-7 Table 6: with Valign="center", Vposition is the
            // baseline's offset FROM the centre, positive = down. "50.0" put
            // every line on the picture's bottom edge. Lines stack about the
            // centre, the top one first (negative).
            let offset = (Double(blockIndex) - Double(totalBlocks - 1) / 2) * lineHeight
            return String(format: "%.1f", offset)
        case .safeArea(.top):
            // Valign="top" measures DOWN from the top edge (Table 6), so the
            // margin is written as it is — "100 − margin" put a top cue at the
            // bottom of the screen. Lines stack downward from the top one.
            return String(format: "%.1f", baseVPosition + Double(blockIndex) * lineHeight)
        default:
            return String(format: "%.1f", baseVPosition)
        }
    }

    /// VPosition: PERCENT of screen height measured from the VAlign anchor
    /// (the validated sample uses VPosition="8.0" VAlign="bottom" = 8 % above
    /// the bottom edge) — not a 0–1 fraction from the top.
    private static func interopVPosition(_ pos: VerticalPosition, blockIndex: Int, totalBlocks: Int, baseVPosition: Double = 8.0, lineHeight: Double = 7.0) -> String {
        switch pos {
        case .percentage(let pct):
            // Our model: 0 = bottom, 100 = top — the same convention as a
            // bottom-anchored VPosition, so the percentage exports verbatim.
            // The stored percentage is the BASELINE (bottom-most) line; earlier
            // blocks stack upward by `lineHeight` so a multi-line custom-positioned
            // cue renders like a regular bottom-anchored cue (top line higher).
            let base = pct
            let vpos = base + Double(totalBlocks - 1 - blockIndex) * lineHeight
            return String(format: "%.1f", max(0.0, min(100.0, vpos)))
        case .safeArea(.center):
            // CineCanvas (TI sheet 20): a positive VPosition shifts the centre
            // DOWN. Lines stack about the centre, the top one first
            // (negative) — every line used to be written at 0, one on top of
            // the other.
            let offset = (Double(blockIndex) - Double(totalBlocks - 1) / 2) * lineHeight
            return String(format: "%.1f", offset)
        case .safeArea(.top):
            // Measured down from the top edge; lines stack downward from the
            // top one instead of all sharing its VPosition.
            return String(format: "%.1f", baseVPosition + Double(blockIndex) * lineHeight)
        case .safeArea(.bottom):
            // The last line sits on the base and each line before it one
            // line height higher, for any number of lines. Only two lines
            // used to be stacked: a cue of three or more was written with
            // every line at the base, one over the other. One and two lines
            // are written exactly as they were.
            let linesBelow = totalBlocks - 1 - blockIndex
            return String(format: "%.1f", linesBelow > 0 ? baseVPosition + Double(linesBelow) * lineHeight
                                                         : baseVPosition)
        case .row(let r):
            return rowVPosition(r, blockIndex: blockIndex, totalBlocks: totalBlocks, baseVPosition: baseVPosition, lineHeight: lineHeight)
        default: // line shifts: written as before (two lines stacked, no other number)
            if totalBlocks == 2 {
                return String(format: "%.1f", blockIndex == 0 ? (baseVPosition + lineHeight) : baseVPosition)
            }
            return String(format: "%.1f", baseVPosition)
        }
    }
}
