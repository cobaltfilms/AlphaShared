import Foundation
import CoreGraphics
import CoreText
import AlphaSubCore

// MARK: - Subtitles drawn over each other
//
// Two subtitles that are on screen at the same time and in the same place are
// drawn one over the other, and the picture shows neither. A DCP makes that
// easy to do by accident: every <Text> carries its own Vposition/Valign, so two
// spots that overlap by a few frames, or a forced translation placed at the
// height of the dialogue, land on the same pixels. Nothing in the timing checks
// sees it — they know when, not where.
//
// This asks the question geometrically, with the boxes the player draws:
// `DCPLineResolver` gives the lines a cue puts on screen (each positioned
// <Text> separately), `DCPLineLayout` measures and places each one exactly as
// `DCPOverlayRenderer` does. No second layout rule is written here.
//
// The rule:
//   * Two lines collide when they are visible during a common interval and
//     their boxes intersect by more than a tolerance on BOTH axes.
//   * Time: a cue is on from its first frame and off on the frame it ends on,
//     so one that ends exactly when the next begins is not simultaneous.
//   * Vertical tolerance: two lines whose baselines are at least 0.8 em apart
//     never collide — the boxes of normally stacked lines overlap by their
//     leading and an ascender's or descender's worth, which is not text over
//     text. Horizontal tolerance: 0.15 em (edges that touch are not a
//     collision).
//   * Without a font to measure with, a line is estimated from the font size
//     and its number of characters, and the finding says so. Placement is the
//     same either way, so two lines at the same Vposition and Valign whose
//     extents meet are caught with or without the font.
//   * Cues are swept in start order against the cues still on screen, so a
//     feature's 2,000 cues are not compared pairwise.

public enum SubtitleOverlapCheck {

    /// What a line is measured with.
    public enum FontSource: Equatable {
        /// The font the shared renderer draws with (the AlphaDCP player, SDI
        /// output): the system UI font.
        case renderer
        /// An installed font, by PostScript or family name.
        case named(String)
        /// A font file's bytes — the font a DCP embeds.
        case data(Data)
        /// No font: estimate from the size and the number of characters.
        case unavailable
    }

    /// The picture and type the lines are laid out for.
    public struct Layout: Equatable {
        /// The picture subtitle positions are measured against, in pixels.
        /// Only its proportions matter. Default: Flat (1998×1080) — the wider
        /// a line is relative to the picture, the more it can meet another,
        /// and Flat is the narrower of the two cinema pictures.
        public var pictureSize: CGSize
        /// DCP font size, points against the 792-point screen.
        public var fontPoints: Double
        public var isBold: Bool
        public var font: FontSource
        /// Where a cue at the safe-area bottom sits, as a fraction of the
        /// picture height (the renderer's and the exporter's 8 %).
        public var safeAreaBottomFraction: Double

        public init(pictureSize: CGSize = CGSize(width: 1998, height: 1080),
                    fontPoints: Double = 40,
                    isBold: Bool = false,
                    font: FontSource = .renderer,
                    safeAreaBottomFraction: Double = 0.08) {
            self.pictureSize = pictureSize
            self.fontPoints = fontPoints
            self.isBold = isBold
            self.font = font
            self.safeAreaBottomFraction = safeAreaBottomFraction
        }

        /// The layout a DCP export of `track` would have: the export's font
        /// size, then the size the track was imported with, then the
        /// exporter's 40; the font the export embeds, else the one it names,
        /// else the renderer's.
        public static func dcp(track: Track, options: ExportOptions?) -> Layout {
            let points = options?.fontSize
                ?? track.metadata["dcp_font_size"].flatMap(Double.init)
                ?? 40
            let bold = (options?.boldFont ?? false)
                || track.metadata["dcp_font_weight"]?.lowercased() == "bold"
            let font: FontSource
            if let data = options?.fontData {
                font = .data(data)
            } else if let name = options?.fontName, !name.isEmpty {
                font = .named(name)
            } else {
                font = .renderer
            }
            return Layout(fontPoints: points > 0 ? points : 40,
                          isBold: bold,
                          font: font,
                          safeAreaBottomFraction: (options?.vPosition ?? 8) / 100)
        }
    }

    /// Two lines drawn over each other.
    public struct Collision: Equatable {
        /// 0-based positions in the track of the two cues, the earlier-starting
        /// one first. Equal when two lines of one cue collide.
        public let firstIndex: Int
        public let secondIndex: Int
        public let firstID: UUID
        public let secondID: UUID
        /// Which of each cue's drawn lines (`DCPLineResolver.lines`) collide.
        public let firstLine: Int
        public let secondLine: Int
        /// The interval both are on screen: from `start` up to, not including,
        /// `end`.
        public let start: Timecode
        public let end: Timecode
        /// The two boxes, normalised to the picture (0…1, top-down).
        public let firstBox: CGRect
        public let secondBox: CGRect
        /// Their intersection, normalised the same way.
        public let intersection: CGRect
        /// The intersection's area over the smaller box's area (0…1).
        public let overlapFraction: Double
        /// True when at least one box was estimated rather than measured.
        public let isEstimate: Bool

        public var isWithinOneCue: Bool { firstIndex == secondIndex }
    }

    /// Every pair of lines in `track` drawn over each other while both are on
    /// screen, in the order the later cue starts.
    public static func collisions(in track: Track, layout: Layout = Layout()) -> [Collision] {
        let subs = track.subtitles
        guard !subs.isEmpty,
              layout.pictureSize.width > 1, layout.pictureSize.height > 1 else { return [] }
        let measurer = Measurer(layout: layout)
        let starts = subs.map(\.startTime.seconds)
        let ends = subs.map(\.endTime.seconds)

        var boxCache = [[CGRect]?](repeating: nil, count: subs.count)
        func boxes(_ i: Int) -> [CGRect] {
            if let cached = boxCache[i] { return cached }
            let p = track.effectivePosition(for: subs[i])
            let lines = DCPLineResolver.lines(
                for: subs[i],
                cuePosition: DCPResolvedPosition(vertical: p.vertical,
                                                 horizontal: p.horizontal,
                                                 alignment: p.alignment))
            let result = lines.map { line -> CGRect in
                // A line with nothing on it is not drawn (`DCPOverlayRenderer`
                // filters it the same way), so it cannot cover anything.
                line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? .null : measurer.frame(for: line)
            }
            boxCache[i] = result
            return result
        }

        var found: [Collision] = []
        func compare(_ a: Int, _ b: Int) {
            let boxesA = boxes(a), boxesB = boxes(b)
            for (la, boxA) in boxesA.enumerated() where !boxA.isNull {
                for (lb, boxB) in boxesB.enumerated() where !boxB.isNull {
                    if a == b && lb <= la { continue }
                    guard let hit = measurer.collision(boxA, boxB) else { continue }
                    found.append(Collision(
                        firstIndex: a, secondIndex: b,
                        firstID: subs[a].id, secondID: subs[b].id,
                        firstLine: la, secondLine: lb,
                        start: starts[a] >= starts[b] ? subs[a].startTime : subs[b].startTime,
                        end: ends[a] <= ends[b] ? subs[a].endTime : subs[b].endTime,
                        firstBox: measurer.normalised(boxA),
                        secondBox: measurer.normalised(boxB),
                        intersection: measurer.normalised(hit.rect),
                        overlapFraction: hit.fraction,
                        isEstimate: measurer.isEstimate))
                }
            }
        }

        // Sweep: in start order, against the cues still on screen.
        let order = subs.indices.sorted {
            starts[$0] != starts[$1] ? starts[$0] < starts[$1] : $0 < $1
        }
        var onScreen: [Int] = []
        for i in order {
            guard ends[i] - starts[i] > timeEpsilon else { continue }
            // Off on the frame it ends on: a cue ending where this one starts
            // is gone by then.
            onScreen.removeAll { ends[$0] <= starts[i] + timeEpsilon }
            for j in onScreen { compare(j, i) }
            if boxes(i).filter({ !$0.isNull }).count > 1 { compare(i, i) }
            onScreen.append(i)
        }
        return found
    }

    /// Well under a frame at any rate, so equal timecodes compare equal after
    /// the frames-to-seconds division.
    static let timeEpsilon = 1e-4

    // MARK: Measuring

    struct Hit { let rect: CGRect; let fraction: Double }

    /// Lays lines out for one `Layout`: measured with a font when there is
    /// one, estimated otherwise, and placed by `DCPLineLayout.lineFrame`
    /// either way.
    struct Measurer {
        let pictureRect: CGRect
        let font: CTFont?
        let fontPixels: CGFloat
        let safeAreaBottomFraction: Double
        let verticalTolerance: CGFloat
        let horizontalTolerance: CGFloat

        var isEstimate: Bool { font == nil }

        /// Average advance of a character, in em, for the estimate. Mixed-case
        /// Latin text with its spaces runs at 0.40 em in the system font and
        /// about 0.47 in Arial; half an em errs wide, towards reporting.
        static let estimatedAdvance: CGFloat = 0.5
        /// Line height in em for the estimate.
        static let estimatedLineHeight: CGFloat = 1.2
        /// Lines whose baselines are this far apart (in em) or more are
        /// stacked, not drawn over each other.
        static let stackedPitch: CGFloat = 0.8
        /// Box overlap across, in em, that is still only edges touching.
        static let touchingWidth: CGFloat = 0.15

        init(layout: Layout) {
            pictureRect = CGRect(origin: .zero, size: layout.pictureSize)
            safeAreaBottomFraction = layout.safeAreaBottomFraction
            fontPixels = DCPLineLayout.drawnFontSize(dcpPoints: layout.fontPoints,
                                                     pictureHeight: layout.pictureSize.height)
            font = Self.resolveFont(layout.font, size: fontPixels, isBold: layout.isBold)

            let lineHeight: CGFloat
            if let font {
                let probe = DCPLineLayout.attributed([TextSegment(text: "Hg", style: [])],
                                                     font: font,
                                                     color: CGColor(gray: 1, alpha: 1),
                                                     alignment: .center, applyRunColors: false)
                lineHeight = DCPLineLayout.measure(probe, maxWidth: .greatestFiniteMagnitude).height
            } else {
                lineHeight = ceil(Self.estimatedLineHeight * fontPixels) + 2
            }
            verticalTolerance = max(0, lineHeight - Self.stackedPitch * fontPixels)
            horizontalTolerance = Self.touchingWidth * fontPixels
        }

        static func resolveFont(_ source: FontSource, size: CGFloat, isBold: Bool) -> CTFont? {
            func bolded(_ font: CTFont) -> CTFont {
                isBold ? CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) ?? font
                       : font
            }
            switch source {
            case .renderer:
                return DCPLineLayout.rendererFont(size: size, isBold: isBold)
            case .named(let name):
                // Core Text substitutes a font for a name it does not know, and
                // a substitute's widths are a guess dressed as a measurement.
                let font = CTFontCreateWithName(name as CFString, size, nil)
                let wanted = name.lowercased()
                let postScript = (CTFontCopyPostScriptName(font) as String).lowercased()
                let family = (CTFontCopyFamilyName(font) as String).lowercased()
                guard postScript == wanted || family == wanted else { return nil }
                return bolded(font)
            case .data(let data):
                guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData)
                else { return nil }
                return bolded(CTFontCreateWithFontDescriptor(descriptor, size, nil))
            case .unavailable:
                return nil
            }
        }

        /// The box `line` is drawn in, top-down, in picture pixels.
        func frame(for line: DCPLinePosition) -> CGRect {
            if let font {
                return DCPLineLayout.layout(line, font: font, color: CGColor(gray: 1, alpha: 1),
                                            pictureRect: pictureRect,
                                            safeAreaBottomFraction: safeAreaBottomFraction).frame
            }
            let size = estimatedSize(line.text)
            return DCPLineLayout.lineFrame(for: line, textSize: size, pictureRect: pictureRect,
                                           safeAreaBottomFraction: safeAreaBottomFraction,
                                           baselineDrop: 0.25 * fontPixels + 1)
        }

        /// Width from the character count, height from the number of rows —
        /// wrapped at the same width Core Text would wrap at.
        func estimatedSize(_ text: String) -> CGSize {
            let maxWidth = DCPLineLayout.maxTextWidth(pictureRect: pictureRect)
            let rowHeight = ceil(Self.estimatedLineHeight * fontPixels)
            var widest: CGFloat = 0
            var rows = 0
            for row in text.components(separatedBy: "\n") {
                let width = CGFloat(row.count) * Self.estimatedAdvance * fontPixels
                rows += max(1, Int(ceil(width / maxWidth)))
                widest = max(widest, min(width, maxWidth))
            }
            return CGSize(width: ceil(widest) + 2, height: CGFloat(max(rows, 1)) * rowHeight + 2)
        }

        /// The intersection of two boxes when it exceeds the tolerance on both
        /// axes, with its share of the smaller box.
        func collision(_ a: CGRect, _ b: CGRect) -> Hit? {
            let rect = a.intersection(b)
            guard !rect.isNull,
                  rect.height > verticalTolerance,
                  rect.width > horizontalTolerance else { return nil }
            let smaller = min(a.width * a.height, b.width * b.height)
            guard smaller > 0 else { return nil }
            return Hit(rect: rect, fraction: min(1, Double(rect.width * rect.height / smaller)))
        }

        func normalised(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / pictureRect.width, y: r.minY / pictureRect.height,
                   width: r.width / pictureRect.width, height: r.height / pictureRect.height)
        }
    }

    // MARK: Conformance findings

    /// One finding per cue that is drawn over something — the later-starting
    /// cue of each pair, which is where the overlap begins — naming what it
    /// covers. `cueNumbers` holds that cue's 1-based number.
    static func perCueIssues(_ collisions: [Collision], in track: Track) -> [ConformanceIssue] {
        let subs = track.subtitles
        var byCue: [Int: [Collision]] = [:]
        for c in strongestPerPair(collisions) { byCue[c.secondIndex, default: []].append(c) }
        return byCue.keys.sorted().map { cue in
            let found = byCue[cue] ?? []
            var sentences = found.map { describe($0, in: subs) }
            if found.contains(where: \.isEstimate) { sentences.append(estimateNote) }
            return ConformanceIssue(
                severity: .warning, kind: .overlapOnScreen, cueNumbers: [cue + 1],
                title: title,
                detail: sentences.joined(separator: " "),
                fix: fix)
        }
    }

    /// One collision per pair of cues — two two-line cues at one place cover
    /// each other line by line, and naming the pair once says it — keeping
    /// the largest overlap, in the order found.
    static func strongestPerPair(_ collisions: [Collision]) -> [Collision] {
        var best: [[Int]: Int] = [:]
        var kept: [Collision] = []
        for c in collisions {
            let pair = [c.firstIndex, c.secondIndex]
            if let at = best[pair] {
                if c.overlapFraction > kept[at].overlapFraction { kept[at] = c }
            } else {
                best[pair] = kept.count
                kept.append(c)
            }
        }
        return kept
    }

    /// One finding for the whole track, listing every cue drawn over another.
    static func summaryIssue(_ collisions: [Collision], in track: Track) -> ConformanceIssue? {
        guard let first = collisions.first else { return nil }
        let cues = Array(Set(collisions.map { $0.secondIndex + 1 })).sorted()
        let cueCountText = String(cues.count)
        let example = describe(first, in: track.subtitles)
        var detail = String(localized: "Subtitles drawn over another one on screen at the same time: \(cueCountText). First: \(example)")
        if collisions.contains(where: \.isEstimate) { detail += " " + estimateNote }
        return ConformanceIssue(severity: .warning, kind: .overlapOnScreen, cueNumbers: cues,
                                title: title, detail: detail, fix: fix)
    }

    static func describe(_ c: Collision, in subs: [Subtitle]) -> String {
        let covered = c.overlapFraction.formatted(.percent.precision(.fractionLength(0)))
        if c.isWithinOneCue {
            let cueNumberText = String(c.firstIndex + 1)
            let cueTimecode = subs[c.firstIndex].startTime.smpteString
            return String(localized: "Two lines of subtitle \(cueNumberText) (\(cueTimecode)) are drawn over each other: \(covered) of the smaller line is covered.")
        }
        let firstNumberText = String(c.firstIndex + 1)
        let firstTimecode = subs[c.firstIndex].startTime.smpteString
        let secondNumberText = String(c.secondIndex + 1)
        let secondTimecode = subs[c.secondIndex].startTime.smpteString
        let fromTimecode = c.start.smpteString
        let toTimecode = c.end.smpteString
        return String(localized: "Subtitles \(firstNumberText) (\(firstTimecode)) and \(secondNumberText) (\(secondTimecode)) are on screen together from \(fromTimecode) to \(toTimecode), and their text overlaps: \(covered) of the smaller line is covered.")
    }

    static var title: String { String(localized: "Subtitles overlap on screen") }

    static var estimateNote: String {
        String(localized: "The font could not be measured: the size of the text is estimated from the font size and the number of characters.")
    }

    static var fix: String {
        String(localized: "Move one of them, or retime them so they are not on screen together. Text over text can be deliberate, a forced translation over dialogue for instance: check it on the picture.")
    }
}
