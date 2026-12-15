import Foundation
import CoreGraphics
import CoreText
import CryptoKit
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
// There are two questions, and they have different answers for the same track,
// because the exporters write every position again in their own terms (a file's
// `Valign="center" Vposition="-3"` leaves here as `Valign="bottom"
// Vposition="53"`, which a projector draws somewhere else):
//
//   * `checkExport` — a document about to be exported. Each line is placed
//     where the exporter of that format WILL WRITE it, by calling the function
//     that writes it (`DCPWrittenPlacement`). What an import remembered of its
//     file is not read.
//   * `checkFile` — a DCP subtitle file as it is: a package being checked, an
//     imported track nothing has edited. Each line is placed where THE FILE
//     puts it (`TextBlock.dcpAnchor`, kept at import), at the time the cue
//     has now. A cue that is not placed and worded as its file had it —
//     its text, a style or a position edited, or never from a DCP — has no
//     anchors, as a whole (`Track.dcpFileAnchors(for:)`), and is left out:
//     never a guess at where it might be. `Report.cuesNotJudged` lists
//     them, the findings end with one line saying how many, and
//     `Track.isAsImportedFromDCP` tells before asking.
//
// A projector does not wrap a line, so neither question wraps one.
//
// The rule, in numbers (em = the font size in pixels on this picture; a DCP
// font size is points against a 792-point screen, so Size 42 is 5.3 % of the
// picture height):
//
//   * Time: both on screen during a common interval. A cue is on from its
//     first frame and off on the frame it ends on, so one that ends when the
//     next begins is not simultaneous.
//   * Down: the two lines' cap bands — from the baseline up to the height of
//     the capitals — overlap by more than 0.02 em. For two lines of one font
//     that is "baselines closer than the cap height": 0.72 em in Arial or
//     Helvetica. Closer than that, the capitals and ascenders of the lower
//     line enter the body of the upper one whatever the letters are. From the
//     cap height up to cap height + descent (0.72–0.93 em) only a descender
//     of the upper line can reach a capital of the lower one: it depends on
//     the letters, it is how tightly set type looks (Size 72 on a 7 % pitch is
//     0.77 em), and it is not reported. 0.02 em is one pixel of a 2K picture
//     at Size 42, and the 0.1 % step positions are written in.
//   * Across: their text overlaps by more than 0.15 em. A line's width
//     includes the side bearings of its end letters — 0.11 em for the two
//     ends together in Arial or Helvetica, up to 0.1 em at one end — so
//     below that the ink at most touches.
//   * Top- and centre-anchored lines are placed both ways a player may read
//     the anchor (top of the ascent or of the capitals; centre of the text or
//     its baseline); between lines of different anchors a collision is
//     reported only when every reading collides. Between lines of one anchor
//     the reading cannot change the verdict.
//   * Measured with the package's own font when it is given and found.
//     Otherwise the system font stands in and the finding says it is an
//     estimate, made to report what holds in the faces packages usually
//     carry: widths at 0.86 of the system font's — a typical condensed
//     face, not a bound (Arial Narrow measures 0.87–0.89 of it, Arial and
//     Helvetica 1.06–1.09; a tighter display face, DIN Condensed at
//     0.64–0.77, is narrower still, and two lines the estimate reports may
//     clear each other in it) — and a cap height of 0.66 em (Times New
//     Roman; sans faces are 0.69–0.77).
//   * `AspectAdjust` stretches a line's width: the export's
//     (`dcp_font_aspect`) for the export, the file's own for the file.
//   * Cues are swept in start order against the cues still on screen, each
//     against at most the 64 most recent — when more than that are on screen
//     together a closing finding says where; a cue's finding names at most
//     three others, and the check stops after 200 cues with findings.
//   * One thing is not a collision to move or retime: lines of ONE cue that
//     the exporter placed itself — they had no position of their own — and
//     wrote at one height. Why is read from what the placement function
//     returned, never assumed (`UnstackedCause`): the cue sits at a line
//     shift, at a row with more lines than the picture holds, or at the
//     default bottom position, and the placement wrote its lines at one
//     height; or the export's line height is 0. Those cues are counted
//     (`Report.unstacked`) and reported once per cause for the track, with
//     advice that holds for that cause. Where the placement stacks the
//     lines there is nothing to say, and nothing is said.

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
        /// `AspectAdjust` of the export's `<Font>`: the factor a player
        /// stretches every line's width by. The file judgement does not read
        /// it — each line there carries its file's own.
        public var aspectAdjust: Double

        public static let flat = CGSize(width: 1998, height: 1080)

        public init(pictureSize: CGSize = Layout.flat,
                    fontPoints: Double = 40,
                    isBold: Bool = false,
                    font: FontSource = .unknown,
                    aspectAdjust: Double = 1) {
            self.pictureSize = pictureSize
            self.fontPoints = fontPoints
            self.isBold = isBold
            self.font = font
            self.aspectAdjust = aspectAdjust
        }

        /// The type a DCP export of `track` writes: the export's font size
        /// (rounded, as the exporters write it), then the size the track was
        /// imported with, then the exporters' 40; the font the export embeds,
        /// else the one it names; the `AspectAdjust` it writes. `pictureSize`:
        /// the package's picture (CPL), or the project's; Flat when not known.
        public static func export(track: Track, options: ExportOptions?,
                                  pictureSize: CGSize? = nil) -> Layout {
            let points = options?.fontSize.map { $0.rounded() }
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
            let aspect = track.metadata["dcp_font_aspect"]
                .flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } ?? 1
            return Layout(pictureSize: pictureSize ?? flat, fontPoints: points, isBold: bold, font: font,
                          aspectAdjust: aspect)
        }

        /// The type of an imported DCP subtitle file itself: the size and
        /// weight of its `<Font>` (42 when it states none, as a player
        /// reads it), and the package's font when the caller has it.
        public static func file(track: Track, pictureSize: CGSize? = nil,
                                font: FontSource = .unknown) -> Layout {
            let points = track.metadata["dcp_font_size"].flatMap(Double.init) ?? DCPTextTree.defaultFontSize
            let bold = track.metadata["dcp_font_weight"]?.lowercased() == "bold"
            return Layout(pictureSize: pictureSize ?? flat, fontPoints: points, isBold: bold, font: font)
        }

        /// Every number finite and in a range a picture can mean: a crafted
        /// file can say `Size="inf"`.
        var sane: Layout {
            var l = self
            let w = pictureSize.width, h = pictureSize.height
            if !(w.isFinite && h.isFinite && w > 1 && h > 1 && w <= 100_000 && h <= 100_000) {
                l.pictureSize = Layout.flat
            }
            l.fontPoints = Layout.sanePoints(fontPoints) ?? 40
            l.aspectAdjust = Layout.saneAspect(aspectAdjust)
            return l
        }

        /// A stretch a player would apply; 1 for anything else.
        static func saneAspect(_ aspect: Double) -> Double {
            aspect.isFinite && DCPLineAnchor.aspectRange.contains(aspect) ? aspect : 1
        }

        static func sanePoints(_ points: Double) -> Double? {
            points.isFinite && points >= 1 ? min(points, 500) : nil
        }
    }

    /// Which question was asked.
    public enum Judgement: String, Equatable {
        /// What the export will write (`checkExport`).
        case export
        /// What the file itself says (`checkFile`).
        case file
    }

    /// Two lines drawn over each other.
    public struct Collision: Equatable {
        /// 0-based positions in the track of the two cues, the earlier-starting
        /// one first. Equal when two lines of one cue collide.
        public let firstIndex: Int
        public let secondIndex: Int
        public let firstID: UUID
        public let secondID: UUID
        /// Which of each cue's lines collide: positions in its `textBlocks`,
        /// one `<Text>` each.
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
        public var judgement: Judgement = .export
        /// At most `listedPerCue` collisions per later cue, in sweep order.
        public var collisions: [Collision] = []
        /// Later cue index → how many more cues it collides with than listed.
        public var morePartners: [Int: Int] = [:]
        /// True when the check stopped at `maxCuesReported`.
        public var isCut = false
        public var isEstimate = false
        /// Where more than `examinedPerCue` cues were first on screen
        /// together: from there on a cue was compared with the most recent
        /// ones only, so an overlap with an older one may be missing.
        public var crowdedAt: Timecode?
        /// `checkFile` only: 0-based positions of the cues that are not
        /// placed and worded as a file wrote them (edited since, or never
        /// from a DCP). They take no part in the check, so "no collision"
        /// says nothing about them — a caller must say so, as
        /// `ConformanceValidator.onScreenOverlaps(inFile:)` does.
        public var cuesNotJudged: [Int] = []
        public var cuesWithoutFileAnchors: Int { cuesNotJudged.count }
        /// `checkExport` only: the cues whose lines this export writes at
        /// one height because the exporter, placing them itself, did not
        /// keep them apart — every one in the track, whatever the limits
        /// above, grouped by why. They are not among `collisions` for that;
        /// a collision of such a cue with another cue is.
        public var unstacked: [Unstacked] = []
        /// All of them, in track order.
        public var unstackedCues: [Int] { unstacked.flatMap(\.cues).sorted() }
    }

    /// Why an export wrote lines of one cue at one height. Read from what
    /// the placement function returned for that cue, not from a rule about
    /// what it is thought to do.
    public enum UnstackedCause: String, Equatable, CaseIterable {
        /// The export's line height is 0: with any other, the placement
        /// keeps these lines apart.
        case zeroLineHeight
        /// The cue is at a teletext row, and the placement wrote its lines
        /// at one height. Rows are stacked downward from the row and moved
        /// up to fit, so this is a block taller than the picture, whose
        /// last lines stop at its foot.
        case row
        /// The cue is at a line shift, and the placement did not stack it.
        case lineShift
        /// The cue is at the default bottom position, and the placement did
        /// not stack it.
        case bottom
    }

    /// The cues one cause puts at one height.
    public struct Unstacked: Equatable {
        public let cause: UnstackedCause
        /// 0-based positions in the track, in order.
        public var cues: [Int]
        /// The fewest lines any of them has.
        public var fewestLines: Int
        /// True when every one of them follows the track's position, so
        /// that changing the track's position moves them; false as soon as
        /// one has a position of its own.
        public var allFollowTheTrack: Bool
    }

    /// The limits that keep a pathological track (every cue on screen at
    /// once, in one place) linear.
    public static let examinedPerCue = 64
    public static let listedPerCue = 3
    public static let maxCuesReported = 200

    // MARK: The two questions

    /// **What the export will write.** For a document about to be exported
    /// as `formatID` (`.dcp_interop`, else ST 428-7) with `options`: every
    /// line where that exporter writes it, at the size and in the font it
    /// writes. Nothing remembered from an import is read.
    public static func checkExport(of track: Track, formatID: FormatID,
                                   options: ExportOptions? = nil,
                                   pictureSize: CGSize? = nil) -> Report {
        checkExport(of: track, formatID: formatID, options: options,
                    layout: .export(track: track, options: options, pictureSize: pictureSize))
    }

    /// As above, laid out for `layout` in place of the export's own type.
    public static func checkExport(of track: Track, formatID: FormatID,
                                   options: ExportOptions?, layout: Layout) -> Report {
        let settings = DCPWrittenPlacement.Settings(track: track, options: options ?? ExportOptions())
        return check(Question(judgement: .export,
                              written: .init(dialect: formatID == .dcp_interop ? .interop : .smpte,
                                             settings: settings),
                              layout: layout.sane), track)
    }

    /// **What the file says.** For a DCP subtitle file as it is — a package
    /// being checked, an imported track nothing has edited: every line where
    /// the file's own `Valign`/`Vposition`/`Halign`/`Hposition` put it, at
    /// the file's font size (the size nested around the line, when the file
    /// nests one, stretched by its `AspectAdjust`), ruby annotations left out
    /// of its width. `font`: the package's, when the caller has it.
    ///
    /// Only cues that are still what the file said are judged
    /// (`Track.dcpFileAnchors(for:)`). Every other cue — and so every cue of
    /// a track that did not come from a DCP — is left out, and counted in
    /// `Report.cuesWithoutFileAnchors`.
    public static func checkFile(_ track: Track, pictureSize: CGSize? = nil,
                                 font: FontSource = .unknown) -> Report {
        checkFile(track, layout: .file(track: track, pictureSize: pictureSize, font: font))
    }

    /// As above, laid out for `layout` in place of the file's own type.
    public static func checkFile(_ track: Track, layout: Layout) -> Report {
        check(Question(judgement: .file, written: nil, layout: layout.sane), track)
    }

    struct Question: Equatable {
        /// How an export places its lines; `nil` for the file judgement,
        /// which places nothing itself.
        struct Written: Equatable {
            let dialect: DCPWrittenPlacement.Dialect
            let settings: DCPWrittenPlacement.Settings
        }
        let judgement: Judgement
        let written: Written?
        let layout: Layout
    }

    // MARK: One run remembered

    /// The check, remembered for the last question asked, so the export
    /// summary and the per-cue list do not each run it.
    private static func check(_ question: Question, _ track: Track) -> Report {
        let key = Key(question, track)
        cacheLock.lock()
        counted.asked += 1
        if let cached = cache, cached.key == key {
            cacheLock.unlock()
            return cached.report
        }
        counted.measured += 1
        cacheLock.unlock()
        let report = run(track, question)
        cacheLock.lock()
        cache = (key, report)
        cacheLock.unlock()
        return report
    }

    nonisolated(unsafe) private static var cache: (key: Key, report: Report)?
    private static let cacheLock = NSLock()

    /// For tests: how many times the check was asked, and how many of those
    /// measured the track. Asking is not free even when the answer is
    /// remembered — the question's key reads every cue and digests the font
    /// file — so a caller that needs two lists asks once and builds both
    /// (`ConformanceValidator.exportFindings`).
    struct Counts: Equatable {
        var asked = 0
        var measured = 0
    }
    nonisolated(unsafe) private static var counted = Counts()
    static var counts: Counts {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return counted
    }

    /// What a remembered run answers for. The font is identified by what it
    /// is — its name, or the SHA-256 of its bytes: two font files of one
    /// length are two fonts.
    struct Key: Equatable {
        enum Font: Equatable { case named(String), digest(Data), unknown }
        let judgement: Judgement
        let written: Question.Written?
        let pictureSize: CGSize
        let fontPoints: Double
        let isBold: Bool
        let aspectAdjust: Double
        let font: Font
        let track: Int

        init(_ q: Question, _ track: Track) {
            judgement = q.judgement
            written = q.written
            pictureSize = q.layout.pictureSize
            fontPoints = q.layout.fontPoints
            isBold = q.layout.isBold
            aspectAdjust = q.layout.aspectAdjust
            switch q.layout.font {
            case .named(let name): font = .named(name)
            case .data(let data): font = .digest(Data(SHA256.hash(data: data)))
            case .unknown: font = .unknown
            }
            self.track = Key.fingerprint(track)
        }

        static func fingerprint(_ track: Track) -> Int {
            var h = Hasher()
            h.combine(track.id)
            h.combine(track.formatOrigin)
            h.combine(String(describing: track.defaultVerticalPosition))
            h.combine(String(describing: track.defaultHorizontalPosition))
            h.combine(track.defaultAlignment.rawValue)
            h.combine(track.subtitles.count)
            for sub in track.subtitles {
                h.combine(sub.id)
                h.combine(sub.startTime.totalFrames); h.combine(sub.endTime.totalFrames)
                h.combine(sub.startTime.frameRate.rawValue)
                h.combine(String(describing: track.effectivePosition(for: sub)))
                h.combine(sub.textBlocks.count)
                for block in sub.textBlocks {
                    h.combine(String(describing: block.verticalPosition))
                    h.combine(String(describing: block.horizontalPosition))
                    h.combine(String(describing: block.dcpAnchor))
                    // Each run with its own style, in order: a bold run moved
                    // along the same words is another line to measure.
                    h.combine(block.segments.count)
                    for seg in block.segments {
                        h.combine(seg.text)
                        h.combine(seg.style.rawValue)
                    }
                }
            }
            return h.finalize()
        }
    }

    /// Well under a frame at any rate, so equal timecodes compare equal after
    /// the frames-to-seconds division.
    static let timeEpsilon = 1e-4

    private static func run(_ track: Track, _ question: Question) -> Report {
        let subs = track.subtitles
        var report = Report()
        report.judgement = question.judgement
        guard !subs.isEmpty else { return report }
        let measurer = Measurer(question: question)
        report.isEstimate = measurer.isEstimate
        if question.judgement == .file {
            report.cuesNotJudged = subs.indices.filter { track.dcpFileAnchors(for: subs[$0]) == nil }
        }
        let starts = subs.map(\.startTime.seconds)
        let ends = subs.map(\.endTime.seconds)
        // Every line measured once. A cue with nothing to place — no text,
        // or, for the file, no anchors — has no rows and takes no part.
        let rows = subs.map { measurer.rows(for: $0, in: track) }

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
            for (ia, ra) in rows[a].enumerated() {
                for (ib, rb) in rows[b].enumerated() {
                    if a == b && ib <= ia { continue }
                    if let hit = Measurer.collision(ra, rb) { return (ra, rb, hit) }
                }
            }
            return nil
        }

        func isOnScreen(_ i: Int) -> Bool { ends[i] - starts[i] > timeEpsilon && !rows[i].isEmpty }

        // Lines of one cue over each other. Where the exporter placed both
        // itself and wrote them at one height, the cue is counted under the
        // reason — every one, before any limit — and is not a collision.
        var within = [(Row, Row, Hit)?](repeating: nil, count: subs.count)
        var unstacked: [UnstackedCause: Unstacked] = [:]
        for i in subs.indices where isOnScreen(i) && rows[i].count > 1 {
            guard let hit = firstHit(i, i) else { continue }
            guard let cause = measurer.unstackedCause(hit.0, hit.1, of: subs[i], in: track) else {
                within[i] = hit
                continue
            }
            var group = unstacked[cause] ?? Unstacked(cause: cause, cues: [], fewestLines: .max,
                                                      allFollowTheTrack: true)
            group.cues.append(i)
            group.fewestLines = min(group.fewestLines, rows[i].count)
            if subs[i].useCustomPosition { group.allFollowTheTrack = false }
            unstacked[cause] = group
        }
        report.unstacked = UnstackedCause.allCases.compactMap { unstacked[$0] }

        // Sweep: in start order, against the cues still on screen. Those are
        // kept as a list in start order, so the most recent are at its end;
        // and because the cues come in start order, the ones that have left
        // the screen at each step are the next in end order. Both are one
        // step per cue: a track with every cue on screen at once costs no
        // more than any other.
        let order = subs.indices.sorted {
            starts[$0] != starts[$1] ? starts[$0] < starts[$1] : $0 < $1
        }
        let leaving = order.filter(isOnScreen).sorted { ends[$0] < ends[$1] }
        var nextLeaving = 0
        var before = [Int](repeating: -1, count: subs.count)
        var after = [Int](repeating: -1, count: subs.count)
        var listed = [Bool](repeating: false, count: subs.count)
        var last = -1
        var onScreenCount = 0
        var cuesReported = 0
        for i in order where isOnScreen(i) {
            // Off on the frame it ends on: a cue ending where this one starts
            // is gone by then.
            while nextLeaving < leaving.count, ends[leaving[nextLeaving]] <= starts[i] + timeEpsilon {
                let gone = leaving[nextLeaving]
                nextLeaving += 1
                guard listed[gone] else { continue }
                listed[gone] = false
                onScreenCount -= 1
                if before[gone] >= 0 { after[before[gone]] = after[gone] }
                if after[gone] >= 0 { before[after[gone]] = before[gone] } else { last = before[gone] }
            }
            var partners = 0
            if let (ra, rb, hit) = within[i] {
                record(i, i, ra, rb, hit)
                partners += 1
            }
            // Never silently: past the window, the report says where.
            if onScreenCount > examinedPerCue, report.crowdedAt == nil {
                report.crowdedAt = subs[i].startTime
            }
            var recent: [Int] = []
            var j = last
            while j >= 0, recent.count < examinedPerCue {
                recent.append(j)
                j = before[j]
            }
            for j in recent.reversed() {
                guard let (ra, rb, hit) = firstHit(j, i) else { continue }
                partners += 1
                if partners <= listedPerCue { record(j, i, ra, rb, hit) }
            }
            if partners > listedPerCue { report.morePartners[i] = partners - listedPerCue }
            if partners > 0 {
                cuesReported += 1
                if cuesReported >= maxCuesReported { report.isCut = true; break }
            }
            before[i] = last
            if last >= 0 { after[last] = i }
            last = i
            listed[i] = true
            onScreenCount += 1
        }
        return report
    }

    // MARK: Placing a line

    /// One line as drawn on the picture, in picture pixels, top-down.
    struct Row {
        let line: Int
        let valign: DCPLineAnchor.Align
        /// The candidate baselines (more than one where the anchor can be
        /// read two ways — see the header).
        let baselines: [CGFloat]
        let minX: CGFloat
        let maxX: CGFloat
        /// The line's own font size in pixels, and the height of its
        /// capitals.
        let em: CGFloat
        let capHeight: CGFloat
        /// Ascent to descent at the first baseline, for reporting.
        let box: CGRect
        /// For a line the exporter placed itself — it had no position of
        /// its own: the height it was written at (`Valign`, and `Vposition`
        /// as a number — "-0.0" and "0.0" are one height) and the cue
        /// position it was placed from. `nil` for a line with a position of
        /// its own, and for every line of the file judgement.
        var placed: (valign: String, vposition: Double, from: VerticalPosition)?
    }

    struct Hit { let rect: CGRect; let fraction: Double }

    /// A font at one size, with the numbers the rule uses.
    struct Face {
        let font: CTFont
        let em: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let capHeight: CGFloat
    }

    final class Measurer {
        let question: Question
        let width: CGFloat
        let height: CGFloat
        let isEstimate: Bool
        private let ownFont: CTFont?
        private var faces: [Double: Face] = [:]

        /// Across: text overlapping by this much (em) or less only touches.
        static let touchingWidth: CGFloat = 0.15
        /// Down: cap bands overlapping by this much (em) or less are not
        /// told apart from bands that meet.
        static let brushingDepth: CGFloat = 0.02
        /// Without the package's font, widths are taken at this share of the
        /// system font's: a typical condensed face, not a bound. Arial
        /// Narrow runs at 0.87–0.89 of it, Arial and Helvetica at 1.06–1.09;
        /// a tighter display face (DIN Condensed, 0.64–0.77) is narrower,
        /// and lines reported from the estimate may clear each other in it —
        /// which is why the finding says it is an estimate.
        static let narrowFactor: CGFloat = 0.86
        /// Without the package's font, the capitals are taken this high
        /// (em): the low end of text faces.
        static let estimatedCapHeight: CGFloat = 0.66

        init(question: Question) {
            self.question = question
            let layout = question.layout
            width = layout.pictureSize.width
            height = layout.pictureSize.height
            let em = DCPOverlayGeometry.fontPixelSize(dcpPoints: layout.fontPoints, pictureHeight: height)
            ownFont = Self.resolveFont(layout.font, size: em, isBold: layout.isBold)
            isEstimate = ownFont == nil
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

        /// The font at a DCP size: the package's, else the stand-in.
        func face(points: Double) -> Face {
            let points = Layout.sanePoints(points) ?? question.layout.fontPoints
            if let known = faces[points] { return known }
            let em = DCPOverlayGeometry.fontPixelSize(dcpPoints: points, pictureHeight: height)
            let font: CTFont
            let capHeight: CGFloat
            if let ownFont {
                font = CTFontCreateCopyWithAttributes(ownFont, em, nil, nil)
                let cap = CTFontGetCapHeight(font)
                capHeight = cap > 0 && cap.isFinite ? cap : Self.estimatedCapHeight * em
            } else {
                font = DCPLineLayout.rendererFont(size: em, isBold: question.layout.isBold)
                capHeight = Self.estimatedCapHeight * em
            }
            let face = Face(font: font, em: em, ascent: CTFontGetAscent(font),
                            descent: CTFontGetDescent(font), capHeight: capHeight)
            faces[points] = face
            return face
        }

        /// The rows `sub` puts on screen. For the file: where its file puts
        /// them, and none at all when the cue is no longer what the file
        /// said — it is not judged. For the export: where the exporter
        /// writes them. Lines with nothing to draw are left out.
        func rows(for sub: Subtitle, in track: Track) -> [Row] {
            let layout = question.layout
            var out: [Row] = []
            guard let written = question.written else {
                guard let anchors = track.dcpFileAnchors(for: sub) else { return [] }
                for (k, (block, anchor)) in zip(sub.textBlocks, anchors).enumerated() {
                    let segments = anchor.baseText.map { [TextSegment(text: $0, style: [])] } ?? block.segments
                    if let row = row(line: k, valign: anchor.valign, vposition: anchor.vposition,
                                     halign: anchor.halign, hposition: anchor.hposition,
                                     segments: segments, points: anchor.fontSize ?? layout.fontPoints,
                                     aspect: anchor.aspect ?? 1) {
                        out.append(row)
                    }
                }
                return out
            }
            let lines = DCPWrittenPlacement.lines(of: sub, in: track, settings: written.settings,
                                                  dialect: written.dialect)
            for (k, line) in lines.enumerated() {
                // The numbers as they are in the file: to the tenth written.
                guard let vposition = Double(line.vposition), let hposition = Double(line.hposition)
                else { continue }
                guard var row = row(line: k, valign: Self.align(line.valign), vposition: vposition,
                                    halign: Self.align(line.halign), hposition: hposition,
                                    segments: line.block.segments, points: layout.fontPoints,
                                    aspect: layout.aspectAdjust)
                else { continue }
                if !line.ownsPosition {
                    row.placed = (line.valign, vposition, line.cueVertical)
                }
                out.append(row)
            }
            return out
        }

        /// Why two colliding lines of `sub` are at one height, when the
        /// exporter put them there itself; `nil` when it did not (a line
        /// has its own position, or the two were written at different
        /// heights) and when the placement did stack the cue and the stack
        /// ran into the edge of the picture — collisions like any other.
        ///
        /// Nothing here knows which positions the exporters stack: the
        /// answer is what `DCPWrittenPlacement.lines` returned for this cue,
        /// and, when the line height is 0, what it returns with one.
        func unstackedCause(_ a: Row, _ b: Row, of sub: Subtitle, in track: Track) -> UnstackedCause? {
            guard let written = question.written,
                  let first = a.placed, let second = b.placed,
                  first.valign == second.valign, first.vposition == second.vposition
            else { return nil }
            if written.settings.lineHeight == 0 {
                // The exporters' own default pitch: does the placement keep
                // these two apart once it has one?
                var withPitch = written.settings
                withPitch.lineHeight = 7.0
                let lines = DCPWrittenPlacement.lines(of: sub, in: track, settings: withPitch,
                                                      dialect: written.dialect)
                if a.line < lines.count, b.line < lines.count,
                   Double(lines[a.line].vposition) != Double(lines[b.line].vposition) {
                    return .zeroLineHeight
                }
            }
            switch first.from {
            case .row: return .row
            case .lineShift: return .lineShift
            case .safeArea(.bottom): return .bottom
            case .percentage, .safeArea(.top), .safeArea(.center): return nil
            }
        }

        static func align(_ word: String) -> DCPLineAnchor.Align {
            DCPLineAnchor.Align(rawValue: word) ?? .center
        }

        /// One `<Text>` placed: measured unwrapped (a projector does not
        /// wrap), positioned by its anchor.
        func row(line: Int, valign: DCPLineAnchor.Align, vposition: Double,
                 halign: DCPLineAnchor.Align, hposition: Double,
                 segments: [TextSegment], points: Double, aspect: Double) -> Row? {
            guard vposition.isFinite, hposition.isFinite else { return nil }
            // A line break inside one <Text> is white space to a player.
            let segments = segments.map { seg -> TextSegment in
                var seg = seg
                seg.text = seg.text.replacingOccurrences(of: "\n", with: " ")
                return seg
            }
            guard !segments.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let face = face(points: points)
            let string = DCPLineLayout.attributed(segments, font: face.font, color: CGColor(gray: 1, alpha: 1),
                                                  alignment: .left, applyRunColors: false)
            let ctLine = CTLineCreateWithAttributedString(string)
            var w = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            guard w.isFinite, w > 0 else { return nil }
            if isEstimate { w *= Self.narrowFactor }
            // AspectAdjust stretches the glyphs across, not down.
            w *= CGFloat(Layout.saneAspect(aspect))

            let h = CGFloat(hposition) / 100
            let minX: CGFloat
            switch halign {
            case .left: minX = width * h
            case .right: minX = width * (1 - h) - w
            default: minX = width * (0.5 + h) - w / 2
            }

            let f = CGFloat(vposition) / 100
            let baselines: [CGFloat]
            switch valign {
            case .top:
                // The anchor is the top of the text: of its ascent, or of
                // its capitals.
                baselines = [height * f + face.ascent, height * f + face.capHeight]
            case .center:
                // The centre of the text, or its baseline (the reading
                // `DCPWrittenPlacement` follows).
                baselines = [height * (0.5 + f) + (face.ascent - face.descent) / 2, height * (0.5 + f)]
            default:
                baselines = [height * (1 - f)]
            }
            let box = CGRect(x: minX, y: baselines[0] - face.ascent, width: w,
                             height: face.ascent + face.descent)
            return Row(line: line, valign: valign, baselines: baselines, minX: minX, maxX: minX + w,
                       em: face.em, capHeight: face.capHeight, box: box, placed: nil)
        }

        /// The overlap of two rows' cap bands when it exceeds the tolerances
        /// on both axes — under every reading of their anchors.
        static func collision(_ a: Row, _ b: Row) -> Hit? {
            let em = min(a.em, b.em)
            let across = min(a.maxX, b.maxX) - max(a.minX, b.minX)
            guard across > touchingWidth * em else { return nil }

            // One player reads one anchor one way for every line; two
            // different anchors are read independently.
            let pairs: [(CGFloat, CGFloat)] = a.valign == b.valign
                ? zip(a.baselines, b.baselines).map { ($0, $1) }
                : a.baselines.flatMap { x in b.baselines.map { (x, $0) } }
            func band(_ ba: CGFloat, _ bb: CGFloat) -> (top: CGFloat, depth: CGFloat) {
                let top = max(ba - a.capHeight, bb - b.capHeight)
                return (top, min(ba, bb) - top)
            }
            guard !pairs.isEmpty,
                  pairs.allSatisfy({ band($0.0, $0.1).depth > brushingDepth * em })
            else { return nil }

            let shown = band(pairs[0].0, pairs[0].1)
            let rect = CGRect(x: max(a.minX, b.minX), y: shown.top, width: across, height: shown.depth)
            let smaller = min(a.maxX - a.minX, b.maxX - b.minX) * min(a.capHeight, b.capHeight)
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
    /// others; then, if the check stopped early or could not compare every
    /// pair, one saying so.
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
        if let note = crowdedNote(report) {
            issues.append(ConformanceIssue(severity: .warning, kind: .overlapOnScreen, cueNumbers: [],
                                           title: title, detail: note, fix: fix))
        }
        issues += unstackedIssues(report, in: track)
        return issues
    }

    /// One finding per cause for the track, however many cues it concerns:
    /// the cues whose lines this export writes at one height. It is the
    /// exporter's placement, not something to move or retime, so each says
    /// why — as read from the placement — and what clears that cause.
    static func unstackedIssues(_ report: Report, in track: Track) -> [ConformanceIssue] {
        report.unstacked.compactMap { group in
            guard let first = group.cues.first else { return nil }
            let countText = String(group.cues.count)
            let firstNumberText = String(first + 1)
            let firstTimecode = track.subtitles[first].startTime.smpteString
            let lead = String(localized: "Subtitles written with all their lines at the same height, one over the other: \(countText). First: subtitle \(firstNumberText) (\(firstTimecode)).")
            let why: String
            var fix: String
            // A position given to the track reaches only the cues that
            // follow it; the export's own layout reaches every cue.
            let byTrackOrSettings = String(localized: "Give the track a vertical position in percent (DCP Subtitle Settings), or export with the layout taken from the export settings, which places every subtitle: both stack the lines.")
            let bySettingsOnly = String(localized: "Export with the layout taken from the export settings, which places every subtitle and stacks its lines. A vertical position given to the track does not reach these subtitles: they have a position of their own.")
            fix = group.allFollowTheTrack ? byTrackOrSettings : bySettingsOnly
            switch group.cause {
            case .zeroLineHeight:
                why = String(localized: "The line height of this export is 0, so the lines of a subtitle are not kept apart.")
                fix = String(localized: "Set a line height above 0 in the export settings.")
            case .row:
                why = String(localized: "They are placed by teletext row, and this export wrote the lines of each at one height.")
            case .lineShift:
                why = String(localized: "They are placed by line shift, and this export wrote the lines of each at one height.")
            case .bottom:
                let linesText = String(group.fewestLines)
                why = String(localized: "They are at the default bottom position and have \(linesText) lines or more, and this export wrote the lines of each at one height.")
            }
            return ConformanceIssue(
                severity: .warning, kind: .overlapOnScreen,
                cueNumbers: group.cues.map { $0 + 1 },
                title: String(localized: "Lines written at the same height"),
                detail: lead + " " + why, fix: fix)
        }
    }

    /// The closing line of a file judgement that left cues out: how many
    /// could not be compared, and which. Information, not a fault
    /// (`ConformanceKind.notComparedWithFile`): without it "no overlap" and
    /// "nothing could be judged" would read the same. `nil` for a track
    /// that is not a DCP import — it has no file to be compared with — and
    /// when every cue was judged.
    static func notComparedIssue(_ report: Report, in track: Track) -> ConformanceIssue? {
        guard report.judgement == .file, track.isOfDCPOrigin, !report.cuesNotJudged.isEmpty else { return nil }
        let countText = String(report.cuesNotJudged.count)
        let totalText = String(track.subtitles.count)
        return ConformanceIssue(
            severity: .warning, kind: .notComparedWithFile,
            cueNumbers: report.cuesNotJudged.map { $0 + 1 },
            title: String(localized: "Not compared with the file"),
            detail: String(localized: "\(countText) of \(totalText) subtitles could not be compared with the file's own positions: their text, style or position is not what the file had. Nothing is said about them here."),
            fix: String(localized: "To check the file as it is, import it again and check that track. An export of this track is checked separately, when it is exported."))
    }

    /// One finding for the whole track, counting the cues drawn over another.
    static func summaryIssue(_ report: Report, in track: Track) -> ConformanceIssue? {
        guard let first = report.collisions.first else {
            // Nothing found, but not everything was compared: say so.
            return crowdedNote(report).map {
                ConformanceIssue(severity: .warning, kind: .overlapOnScreen, cueNumbers: [],
                                 title: title, detail: $0, fix: fix)
            }
        }
        let cues = Array(Set(report.collisions.map { $0.secondIndex + 1 })).sorted()
        let cueCountText = String(cues.count)
        let example = describe(first, in: track.subtitles)
        var detail = String(localized: "Subtitles drawn over another one on screen at the same time: \(cueCountText). First: \(example)")
        if report.isCut { detail += " " + cutNote }
        if let note = crowdedNote(report) { detail += " " + note }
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

    /// More cues on screen at once than each is compared with: where, so
    /// the passage can be looked at.
    static func crowdedNote(_ report: Report) -> String? {
        guard let at = report.crowdedAt else { return nil }
        let limitText = String(examinedPerCue)
        let atTimecode = at.smpteString
        return String(localized: "More than \(limitText) subtitles are on screen at the same time from \(atTimecode): each was compared with the \(limitText) before it only. Check that passage on the picture.")
    }

    static var fix: String {
        String(localized: "Move one of them, or retime them so they are not on screen together. Text over text can be deliberate, a forced translation over dialogue for instance: check it on the picture.")
    }
}
