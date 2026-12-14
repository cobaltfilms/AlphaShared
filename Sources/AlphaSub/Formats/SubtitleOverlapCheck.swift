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
// The question is asked of the file a projector reads, not of the preview: a
// projector does not wrap a line, and it places a line by its own Valign —
// which the model's single percentage cannot say (`Valign="center"
// Vposition="-3"` and `Valign="bottom" Vposition="53"` are both 53 %). So each
// line is placed from what the file says (`TextBlock.dcpAnchor`, kept at
// import) or, for a line authored here, from what the exporters write for its
// position (`DCPVertical`, `DCPHorizontal`). A line whose position the check
// cannot know that way is left out: no verdict from a guess.
//
// The rule, in numbers (em = the font size in pixels on this picture):
//   * Time: both on screen during a common interval. A cue is on from its
//     first frame and off on the frame it ends on, so one that ends when the
//     next begins is not simultaneous.
//   * Down: the two lines' cap bands (cap height down to the baseline) overlap
//     by more than 0.1 em. For two lines of one font that is "baselines less
//     than cap height − 0.1 em apart" — 0.6 em in the system font — so a
//     stack at any normal spacing (≥ 0.8 em) is silent, descenders and accents
//     brushing the next line included.
//   * Across: their text overlaps by more than 0.15 em.
//   * Top- and centre-anchored lines are placed both ways a player may read
//     the anchor (top of the ascent or of the capitals; centre of the text or
//     its baseline); between lines of different anchors a collision is
//     reported only when every reading collides. Between lines of one anchor
//     the reading cannot change the verdict.
//   * Measured with the package's own font when it is given and found.
//     Otherwise the system font stands in, every width is taken at 0.8 of
//     what it measures, and the finding says it is an estimate.
//   * Cues are swept in start order against the cues still on screen, each
//     against at most the 64 most recent; a cue's finding names at most three
//     others, and the check stops after 200 cues with findings.

public enum SubtitleOverlapCheck {

    /// What a line is measured with.
    public enum FontSource: Equatable {
        /// An installed font, by PostScript or family name.
        case named(String)
        /// A font file's bytes — the font a DCP embeds.
        case data(Data)
        /// The package's font is not known: estimate.
        case unknown
    }

    /// The picture and type the lines are laid out for.
    public struct Layout: Equatable {
        /// The picture subtitle positions are measured against, in pixels;
        /// only its proportions matter. Default Flat (1998×1080). A package's
        /// own picture — the CPL's — gives the right answer: a line is
        /// relatively wider on a Flat picture than on a Scope one.
        public var pictureSize: CGSize
        /// DCP font size, points against the 792-point screen.
        public var fontPoints: Double
        public var isBold: Bool
        public var font: FontSource
        /// The Vposition the exporters write for a safe-area line (percent).
        public var baseVPosition: Double

        public static let flat = CGSize(width: 1998, height: 1080)

        public init(pictureSize: CGSize = Layout.flat,
                    fontPoints: Double = 40,
                    isBold: Bool = false,
                    font: FontSource = .unknown,
                    baseVPosition: Double = 8) {
            self.pictureSize = pictureSize
            self.fontPoints = fontPoints
            self.isBold = isBold
            self.font = font
            self.baseVPosition = baseVPosition
        }

        /// The layout of a DCP export of `track`: the export's font size, then
        /// the size the track was imported with, then the exporters' 40; the
        /// font the export embeds, else the one it names. `pictureSize`: the
        /// package's picture (CPL), or the project's; Flat when not known.
        public static func dcp(track: Track, options: ExportOptions?,
                               pictureSize: CGSize? = nil) -> Layout {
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
                font = .unknown
            }
            // The exporters' base: the option, then the track's own default
            // percentage, then 8 (`DCPSMPTEExporter`, `DCPInterOpExporter`).
            let base: Double
            if let v = options?.vPosition {
                base = v
            } else if case .percentage(let pct) = track.defaultVerticalPosition {
                base = pct
            } else {
                base = 8
            }
            return Layout(pictureSize: pictureSize ?? flat, fontPoints: points,
                          isBold: bold, font: font, baseVPosition: base)
        }

        /// Every number finite and in a range a picture can mean: a crafted
        /// file can say `Size="inf"`.
        var sane: Layout {
            var l = self
            let w = pictureSize.width, h = pictureSize.height
            if !(w.isFinite && h.isFinite && w > 1 && h > 1 && w <= 100_000 && h <= 100_000) {
                l.pictureSize = Layout.flat
            }
            l.fontPoints = fontPoints.isFinite && fontPoints >= 1 ? min(fontPoints, 500) : 40
            l.baseVPosition = baseVPosition.isFinite ? min(max(baseVPosition, 0), 100) : 8
            return l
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
        /// Which of each cue's lines collide (in `DCPLineResolver.lines`
        /// order).
        public let firstLine: Int
        public let secondLine: Int
        /// The interval both are on screen: from `start` up to, not including,
        /// `end`.
        public let start: Timecode
        public let end: Timecode
        /// The two lines' text (ascent to descent, advance width), normalised
        /// to the picture (0…1, top-down).
        public let firstBox: CGRect
        public let secondBox: CGRect
        /// The overlap of their cap bands, normalised the same way.
        public let intersection: CGRect
        /// That overlap over the smaller cap band (0…1).
        public let overlapFraction: Double
        /// True when the package's font was not there to measure with.
        public let isEstimate: Bool

        public var isWithinOneCue: Bool { firstIndex == secondIndex }
    }

    /// What the check found, within its limits.
    public struct Report: Equatable {
        /// At most `listedPerCue` collisions per later cue, in sweep order.
        public var collisions: [Collision] = []
        /// Later cue index → how many more cues it collides with than listed.
        public var morePartners: [Int: Int] = [:]
        /// True when the check stopped at `maxCuesReported`.
        public var isCut = false
        public var isEstimate = false
    }

    /// The limits that keep a pathological track (every cue on screen at
    /// once, in one place) linear.
    public static let examinedPerCue = 64
    public static let listedPerCue = 3
    public static let maxCuesReported = 200

    /// Every pair of lines drawn over each other, within the limits.
    public static func collisions(in track: Track, layout: Layout = Layout()) -> [Collision] {
        check(track, layout: layout).collisions
    }

    /// The check, remembered for the last track and layout asked about, so
    /// the export summary and the per-cue list do not each run it.
    public static func check(_ track: Track, layout: Layout = Layout()) -> Report {
        let layout = layout.sane
        let key = fingerprint(track, layout)
        cacheLock.lock()
        if let cached = cache, cached.key == key {
            cacheLock.unlock()
            return cached.report
        }
        cacheLock.unlock()
        let report = run(track, layout: layout)
        cacheLock.lock()
        cache = (key, report)
        cacheLock.unlock()
        return report
    }

    nonisolated(unsafe) private static var cache: (key: Int, report: Report)?
    private static let cacheLock = NSLock()

    private static func fingerprint(_ track: Track, _ layout: Layout) -> Int {
        var h = Hasher()
        h.combine(track.id)
        h.combine(layout.pictureSize.width); h.combine(layout.pictureSize.height)
        h.combine(layout.fontPoints); h.combine(layout.isBold); h.combine(layout.baseVPosition)
        h.combine(String(describing: layout.font))
        h.combine(track.subtitles.count)
        for sub in track.subtitles {
            h.combine(sub.id)
            h.combine(sub.startTime.totalFrames); h.combine(sub.endTime.totalFrames)
            h.combine(sub.startTime.frameRate.rawValue)
            h.combine(String(describing: track.effectivePosition(for: sub)))
            for block in sub.textBlocks {
                h.combine(block.plainText)
                h.combine(String(describing: block.verticalPosition))
                h.combine(String(describing: block.horizontalPosition))
                h.combine(String(describing: block.dcpAnchor))
                for seg in block.segments { h.combine(seg.style.rawValue) }
            }
        }
        return h.finalize()
    }

    /// Well under a frame at any rate, so equal timecodes compare equal after
    /// the frames-to-seconds division.
    static let timeEpsilon = 1e-4

    private static func run(_ track: Track, layout: Layout) -> Report {
        let subs = track.subtitles
        var report = Report()
        guard !subs.isEmpty else { return report }
        let measurer = Measurer(layout: layout)
        report.isEstimate = measurer.isEstimate
        let starts = subs.map(\.startTime.seconds)
        let ends = subs.map(\.endTime.seconds)

        var rowCache = [[Row]?](repeating: nil, count: subs.count)
        func rows(_ i: Int) -> [Row] {
            if let cached = rowCache[i] { return cached }
            let result = measurer.rows(for: subs[i], in: track)
            rowCache[i] = result
            return result
        }

        func record(_ a: Int, _ b: Int, _ ra: Row, _ rb: Row, _ hit: Hit) {
            report.collisions.append(Collision(
                firstIndex: a, secondIndex: b,
                firstID: subs[a].id, secondID: subs[b].id,
                firstLine: ra.line, secondLine: rb.line,
                start: starts[a] >= starts[b] ? subs[a].startTime : subs[b].startTime,
                end: ends[a] <= ends[b] ? subs[a].endTime : subs[b].endTime,
                firstBox: measurer.normalised(ra.box), secondBox: measurer.normalised(rb.box),
                intersection: measurer.normalised(hit.rect),
                overlapFraction: hit.fraction,
                isEstimate: measurer.isEstimate))
        }

        /// The first pair of rows of `a` and `b` that collide.
        func firstHit(_ a: Int, _ b: Int) -> (Row, Row, Hit)? {
            let rowsA = rows(a), rowsB = rows(b)
            for (ia, ra) in rowsA.enumerated() {
                for (ib, rb) in rowsB.enumerated() {
                    if a == b && ib <= ia { continue }
                    if let hit = measurer.collision(ra, rb) { return (ra, rb, hit) }
                }
            }
            return nil
        }

        // Sweep: in start order, against the cues still on screen.
        let order = subs.indices.sorted {
            starts[$0] != starts[$1] ? starts[$0] < starts[$1] : $0 < $1
        }
        var onScreen: [Int] = []
        var cuesReported = 0
        for i in order {
            guard ends[i] - starts[i] > timeEpsilon else { continue }
            // Off on the frame it ends on: a cue ending where this one starts
            // is gone by then.
            onScreen.removeAll { ends[$0] <= starts[i] + timeEpsilon }
            var partners = 0
            if rows(i).count > 1, let (ra, rb, hit) = firstHit(i, i) {
                record(i, i, ra, rb, hit)
                partners += 1
            }
            for j in onScreen.suffix(examinedPerCue) {
                guard let (ra, rb, hit) = firstHit(j, i) else { continue }
                partners += 1
                if partners <= listedPerCue { record(j, i, ra, rb, hit) }
            }
            if partners > listedPerCue { report.morePartners[i] = partners - listedPerCue }
            if partners > 0 {
                cuesReported += 1
                if cuesReported >= maxCuesReported { report.isCut = true; break }
            }
            onScreen.append(i)
        }
        return report
    }

    // MARK: Placing a line as the file does

    /// Where a line's position comes from, vertically.
    enum Vertical: Equatable {
        /// `Valign` and `Vposition`, as the file says or the exporters write.
        case anchored(DCPLineAnchor.Align, Double)
        /// Row `index` of a cue-level block the exporters stack by a rule of
        /// their own: known only to coincide with the same row of a block
        /// with the same position and number of rows.
        case stacked(key: String, index: Int)
    }

    /// One line as drawn on the picture, in picture pixels, top-down.
    struct Row {
        let line: Int
        let vertical: Vertical
        /// The candidate baselines (more than one where the anchor can be
        /// read two ways — see the header).
        let baselines: [CGFloat]
        let minX: CGFloat
        let maxX: CGFloat
        /// Ascent to descent at the first baseline, for reporting.
        let box: CGRect
    }

    struct Hit { let rect: CGRect; let fraction: Double }

    struct Measurer {
        let width: CGFloat
        let height: CGFloat
        let font: CTFont
        let isEstimate: Bool
        let em: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let capHeight: CGFloat
        let baseVPosition: Double

        /// Across: text overlapping by this much (em) or less only touches.
        static let touchingWidth: CGFloat = 0.15
        /// Down: cap bands overlapping by this much (em) or less only brush.
        static let brushingDepth: CGFloat = 0.1
        /// Without the package's font, widths are taken at this share of the
        /// system font's: condensed subtitle faces (Arial Narrow, Helvetica
        /// Condensed) run at about 0.82 of their regular cut, and the system
        /// font is itself narrower than the Arial or Helvetica most packages
        /// embed — so two lines reported this way meet in any likely font.
        static let narrowFactor: CGFloat = 0.8

        init(layout: Layout) {
            width = layout.pictureSize.width
            height = layout.pictureSize.height
            em = DCPOverlayGeometry.fontPixelSize(dcpPoints: layout.fontPoints, pictureHeight: height)
            baseVPosition = layout.baseVPosition
            if let own = Self.resolveFont(layout.font, size: em, isBold: layout.isBold) {
                font = own
                isEstimate = false
            } else {
                font = DCPLineLayout.rendererFont(size: em, isBold: layout.isBold)
                isEstimate = true
            }
            ascent = CTFontGetAscent(font)
            descent = CTFontGetDescent(font)
            let cap = CTFontGetCapHeight(font)
            capHeight = cap > 0 && cap.isFinite ? cap : 0.7 * em
        }

        static func resolveFont(_ source: FontSource, size: CGFloat, isBold: Bool) -> CTFont? {
            func bolded(_ font: CTFont) -> CTFont {
                isBold ? CTFontCreateCopyWithSymbolicTraits(font, size, nil, .traitBold, .traitBold) ?? font
                       : font
            }
            switch source {
            case .named(let name):
                // Core Text substitutes a font for a name it does not know, and
                // a substitute's widths are a guess dressed as a measurement.
                let font = CTFontCreateWithName(name as CFString, size, nil)
                let wanted = name.lowercased()
                let names = [CTFontCopyPostScriptName(font), CTFontCopyFamilyName(font),
                             CTFontCopyFullName(font)].map { ($0 as String).lowercased() }
                guard names.contains(wanted) else { return nil }
                return bolded(font)
            case .data(let data):
                guard let descriptor = CTFontManagerCreateFontDescriptorFromData(data as CFData)
                else { return nil }
                return bolded(CTFontCreateWithFontDescriptor(descriptor, size, nil))
            case .unknown:
                return nil
            }
        }

        /// The rows `sub` puts on screen, each placed as the file does. Rows
        /// whose position cannot be known are left out.
        func rows(for sub: Subtitle, in track: Track) -> [Row] {
            let p = track.effectivePosition(for: sub)
            let cue = DCPResolvedPosition(vertical: p.vertical, horizontal: p.horizontal, alignment: p.alignment)
            let lines = DCPLineResolver.lines(for: sub, cuePosition: cue)
            let blocks = InlineStyling.completingLinePositions(sub.textBlocks, cueVertical: cue.vertical)
            let placedLineByLine = blocks.contains { $0.verticalPosition != nil || $0.horizontalPosition != nil }
            let sources = blocks.filter { !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

            var out: [Row] = []
            for (k, line) in lines.enumerated() {
                let textRows = Self.splitRows(line.segments)
                    .filter { !$0.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                guard !textRows.isEmpty else { continue }
                if placedLineByLine {
                    // One <Text> per line; a line break inside one is not
                    // something the check can place.
                    guard sources.count == lines.count, textRows.count == 1 else { continue }
                    let block = sources[k]
                    let anchor = block.dcpAnchor
                    let vertical: Vertical?
                    if let anchor, anchor.vertical == block.verticalPosition {
                        vertical = .anchored(anchor.valign, anchor.vposition)
                    } else if block.verticalPosition != nil || blocks.count == 1 {
                        vertical = Self.written(line.vertical, base: baseVPosition)
                    } else {
                        vertical = nil   // hung from the cue among placed lines: stacked by the exporter
                    }
                    let horizontal: (DCPLineAnchor.Align, Double)
                    if let anchor, anchor.horizontal == block.horizontalPosition {
                        horizontal = (anchor.halign, anchor.hposition)
                    } else {
                        horizontal = Self.written(line.horizontal, alignment: line.alignment)
                    }
                    if let vertical, let row = row(line: k, vertical: vertical, horizontal: horizontal,
                                                   segments: textRows[0]) {
                        out.append(row)
                    }
                } else {
                    let horizontal = Self.written(line.horizontal, alignment: line.alignment)
                    for (r, segments) in textRows.enumerated() {
                        let vertical: Vertical? = textRows.count == 1
                            ? Self.written(line.vertical, base: baseVPosition)
                            : .stacked(key: "\(line.vertical)|\(textRows.count)", index: r)
                        let shown = stackBaseline(line.vertical, row: r, of: textRows.count)
                        if let vertical, let row = row(line: k, vertical: vertical, horizontal: horizontal,
                                                       segments: segments, stackBaseline: shown) {
                            out.append(row)
                        }
                    }
                }
            }
            return out
        }

        /// What the exporters write for a model position on a line of its
        /// own (`DCPVertical`); nil for the positions they do not write as
        /// one line (teletext rows, line shifts).
        static func written(_ v: VerticalPosition, base: Double) -> Vertical? {
            switch v {
            case .percentage, .safeArea:
                let a = DCPVertical.attributes(vertical: v, baseVPosition: base)
                switch a.valign {
                case "top": return .anchored(.top, a.vposition)
                case "center": return .anchored(.center, a.vposition)
                default: return .anchored(.bottom, a.vposition)
                }
            case .row, .lineShift:
                return nil
            }
        }

        static func written(_ h: HorizontalPosition, alignment: TextAlignment) -> (DCPLineAnchor.Align, Double) {
            let a = DCPHorizontal.attributes(horizontal: h, alignment: alignment)
            switch a.halign {
            case "left": return (.left, a.hposition)
            case "right": return (.right, a.hposition)
            default: return (.center, a.hposition)
            }
        }

        static func splitRows(_ segments: [TextSegment]) -> [[TextSegment]] {
            var rows: [[TextSegment]] = [[]]
            for seg in segments {
                for (i, part) in seg.text.components(separatedBy: "\n").enumerated() {
                    if i > 0 { rows.append([]) }
                    if !part.isEmpty { rows[rows.count - 1].append(TextSegment(text: part, style: seg.style)) }
                }
            }
            return rows
        }

        /// One row placed: measured unwrapped (a projector does not wrap),
        /// positioned by its anchor.
        /// Where a row of a stacked block is shown in a finding: a line pitch
        /// of 1.2 em from the block's anchor. Never used for a verdict.
        func stackBaseline(_ v: VerticalPosition, row r: Int, of n: Int) -> CGFloat {
            let pitch = 1.2 * em
            guard case .anchored(let align, let pos)? = Self.written(v, base: baseVPosition) else {
                return height * (1 - CGFloat(baseVPosition) / 100) - CGFloat(n - 1 - r) * pitch
            }
            let f = CGFloat(pos) / 100
            switch align {
            case .top: return height * f + ascent + CGFloat(r) * pitch
            case .center: return height * (0.5 + f) + (CGFloat(r) - CGFloat(n - 1) / 2) * pitch
            default: return height * (1 - f) - CGFloat(n - 1 - r) * pitch
            }
        }

        func row(line: Int, vertical: Vertical, horizontal: (DCPLineAnchor.Align, Double),
                 segments: [TextSegment], stackBaseline: CGFloat = 0) -> Row? {
            guard horizontal.1.isFinite else { return nil }
            let string = DCPLineLayout.attributed(segments, font: font, color: CGColor(gray: 1, alpha: 1),
                                                  alignment: .left, applyRunColors: false)
            let ctLine = CTLineCreateWithAttributedString(string)
            var w = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            guard w.isFinite, w > 0 else { return nil }
            if isEstimate { w *= Self.narrowFactor }

            let h = CGFloat(horizontal.1) / 100
            let minX: CGFloat
            switch horizontal.0 {
            case .left: minX = width * h
            case .right: minX = width * (1 - h) - w
            default: minX = width * (0.5 + h) - w / 2
            }

            let baselines: [CGFloat]
            switch vertical {
            case .anchored(let align, let v):
                guard v.isFinite else { return nil }
                let f = CGFloat(v) / 100
                switch align {
                case .top:
                    // The anchor is the top of the text: of its ascent, or of
                    // its capitals.
                    baselines = [height * f + ascent, height * f + capHeight]
                case .center:
                    // The centre of the text, or its baseline (the reading
                    // `DCPSMPTEExporter` follows).
                    baselines = [height * (0.5 + f) + (ascent - descent) / 2, height * (0.5 + f)]
                default:
                    baselines = [height * (1 - f)]
                }
            case .stacked:
                // Only compared with the same row of an identical stack, and
                // never against an anchored line.
                baselines = [stackBaseline]
            }
            let box = CGRect(x: minX, y: baselines[0] - ascent, width: w, height: ascent + descent)
            return Row(line: line, vertical: vertical, baselines: baselines,
                       minX: minX, maxX: minX + w, box: box)
        }

        /// The overlap of two rows' cap bands when it exceeds the tolerances
        /// on both axes — under every reading of their anchors.
        func collision(_ a: Row, _ b: Row) -> Hit? {
            let across = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            guard across > Self.touchingWidth * em else { return nil }

            let pairs: [(CGFloat, CGFloat)]
            switch (a.vertical, b.vertical) {
            case (.stacked(let ka, let ia), .stacked(let kb, let ib)):
                guard ka == kb, ia == ib else { return nil }
                pairs = [(a.baselines[0], a.baselines[0])]
            case (.anchored(let alignA, _), .anchored(let alignB, _)):
                if alignA == alignB {
                    pairs = zip(a.baselines, b.baselines).map { ($0, $1) }
                } else {
                    pairs = a.baselines.flatMap { x in b.baselines.map { (x, $0) } }
                }
            default:
                return nil   // one known, one not: no verdict
            }
            let allowed = capHeight - Self.brushingDepth * em
            guard !pairs.isEmpty, pairs.allSatisfy({ abs($0.0 - $0.1) < allowed }) else { return nil }

            let (ba, bb) = pairs[0]
            let top = max(ba, bb) - capHeight
            let rect = CGRect(x: max(a.minX, b.minX), y: top,
                              width: across, height: min(ba, bb) - top)
            let smaller = min(a.maxX - a.minX, b.maxX - b.minX) * capHeight
            let fraction = smaller > 0 ? Double(rect.width * rect.height / smaller) : 1
            return Hit(rect: rect, fraction: min(1, max(0, fraction)))
        }

        func normalised(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX / width, y: r.minY / height,
                   width: r.width / width, height: r.height / height)
        }
    }

    // MARK: Conformance findings

    /// One finding per cue drawn over something — the later-starting cue of
    /// each pair, which is where the overlap begins — naming up to three
    /// others; then, if the check stopped early, one saying so.
    static func perCueIssues(_ report: Report, in track: Track) -> [ConformanceIssue] {
        let subs = track.subtitles
        var byCue: [Int: [Collision]] = [:]
        for c in report.collisions { byCue[c.secondIndex, default: []].append(c) }
        var issues: [ConformanceIssue] = byCue.keys.sorted().map { cue in
            var sentences = (byCue[cue] ?? []).map { describe($0, in: subs) }
            if let more = report.morePartners[cue] {
                let moreText = String(more)
                sentences.append(String(localized: "It is also on screen with \(moreText) more subtitles in the same place."))
            }
            if report.isEstimate { sentences.append(estimateNote) }
            return ConformanceIssue(
                severity: .warning, kind: .overlapOnScreen, cueNumbers: [cue + 1],
                title: title, detail: sentences.joined(separator: " "), fix: fix)
        }
        if report.isCut {
            issues.append(ConformanceIssue(severity: .warning, kind: .overlapOnScreen, cueNumbers: [],
                                           title: title, detail: cutNote, fix: fix))
        }
        return issues
    }

    /// One finding for the whole track, counting the cues drawn over another.
    static func summaryIssue(_ report: Report, in track: Track) -> ConformanceIssue? {
        guard let first = report.collisions.first else { return nil }
        let cues = Array(Set(report.collisions.map { $0.secondIndex + 1 })).sorted()
        let cueCountText = String(cues.count)
        let example = describe(first, in: track.subtitles)
        var detail = String(localized: "Subtitles drawn over another one on screen at the same time: \(cueCountText). First: \(example)")
        if report.isCut { detail += " " + cutNote }
        if report.isEstimate { detail += " " + estimateNote }
        return ConformanceIssue(severity: .warning, kind: .overlapOnScreen, cueNumbers: cues,
                                title: title, detail: detail, fix: fix)
    }

    static func describe(_ c: Collision, in subs: [Subtitle]) -> String {
        if c.isWithinOneCue {
            let cueNumberText = String(c.firstIndex + 1)
            let cueTimecode = subs[c.firstIndex].startTime.smpteString
            return String(localized: "Two lines of subtitle \(cueNumberText) (\(cueTimecode)) are drawn over each other.")
        }
        let firstNumberText = String(c.firstIndex + 1)
        let firstTimecode = subs[c.firstIndex].startTime.smpteString
        let secondNumberText = String(c.secondIndex + 1)
        let secondTimecode = subs[c.secondIndex].startTime.smpteString
        let fromTimecode = c.start.smpteString
        let toTimecode = c.end.smpteString
        return String(localized: "Subtitles \(firstNumberText) (\(firstTimecode)) and \(secondNumberText) (\(secondTimecode)) are on screen together from \(fromTimecode) to \(toTimecode), with their text in the same place.")
    }

    static var title: String { String(localized: "Subtitles overlap on screen") }

    static var estimateNote: String {
        String(localized: "Estimated without the package's font: lines are reported only where they would meet even in a narrow font.")
    }

    static var cutNote: String {
        let limitText = String(maxCuesReported)
        return String(localized: "The check stopped after \(limitText) subtitles drawn over another: there are more. Check the track on the picture.")
    }

    static var fix: String {
        String(localized: "Move one of them, or retime them so they are not on screen together. Text over text can be deliberate, a forced translation over dialogue for instance: check it on the picture.")
    }
}
