import Foundation
import AlphaSubCore

// MARK: - Cue → cc_data encoder
//
// Turns a track into the per-frame cc_data triplets every CEA transport
// carries (MCC lines, H.264 SEI, MXF ANC): CEA-608 pop-on captions on CC1 and a
// CEA-708 service 1 window per cue.
//
// Caption data has a fixed bandwidth: one 608 pair per frame, a few 708 bytes
// per frame. A cue therefore has to be *loaded* ahead of the frame it appears
// on, which is what SCC authoring does too. Messages are placed backwards from
// their deadline into free slots, then pushed forward only where that would
// land before frame 0. A dense run of cues can therefore appear a few frames
// late, but never out of order.

public enum CEACaptionEncoder {

    public struct Frame {
        public var number: Int64
        public var triplets: [CCTriplet]
    }

    public enum EncodeError: LocalizedError {
        case unsupportedFrameRate(FrameRate)
        /// The captions span more than `maxSpanHours`.
        case spanTooLong(hours: Int)

        public var errorDescription: String? {
            switch self {
            case .unsupportedFrameRate(let rate):
                return String(localized: "Captions cannot be encoded at \(rate.label).")
            case .spanTooLong(let hours):
                return String(localized: "The captions span \(hours) hours; at most \(CEACaptionEncoder.maxSpanHours) can be encoded.")
            }
        }
    }

    /// The longest stretch, first caption byte to last, encoded. One record
    /// is built per frame in between, and a cue an imported file placed at
    /// hour 99 999 999 999 asked for 16 petabytes (security review
    /// 2026-12-02, L-1). A day is more than any programme.
    public static let maxSpanHours = 24

    // MARK: Public

    /// All frames from the first transmitted caption byte to the last.
    public static func frames(for track: Track, rate: FrameRate,
                              include608: Bool = true, include708: Bool = true) throws -> [Frame] {
        guard let code = CDP.rateCode(for: rate) else { throw EncodeError.unsupportedFrameRate(rate) }
        let total = CDP.tripletCount(forCode: code)
        let k = total - 2                           // 708 pair slots per frame
        let cues = prepare(track, rate: rate)
        guard !cues.isEmpty else { return [] }

        var pairs608: [Int: (UInt8, UInt8)] = [:]
        if include608 { place608(cues, into: &pairs608) }

        var pairs708: [Int: CCTriplet] = [:]
        if include708 { place708(cues, slotsPerFrame: k, into: &pairs708) }

        let frameNumbers = Set(pairs608.keys).union(pairs708.keys.map { $0 / k })
        guard let lo = frameNumbers.min(), let hi = frameNumbers.max() else { return [] }
        let maxSpan = maxSpanHours * 3600 * rate.nominalFPS
        guard hi - lo < maxSpan else {
            throw EncodeError.spanTooLong(hours: (hi - lo) / (3600 * rate.nominalFPS))
        }
        var out: [Frame] = []
        out.reserveCapacity(hi - lo + 1)
        for f in lo...hi {
            var t: [CCTriplet] = []
            if let p = pairs608[f] {
                t.append(CCTriplet(valid: true, type: 0, d1: CEA608Encoder.withOddParity(p.0), d2: CEA608Encoder.withOddParity(p.1)))
            } else {
                t.append(.field1Null)
            }
            t.append(.field2Null)
            for s in 0..<k { t.append(pairs708[f * k + s] ?? .padding) }
            out.append(Frame(number: Int64(f), triplets: t))
        }
        return out
    }

    // MARK: Cue preparation

    private struct Run {
        var text: String
        var italic: Bool
        var underline: Bool
        var color: TextColor?
    }

    private struct Cue {
        var start: Int
        var end: Int
        var lines: [[Run]]
        var vertical: SafeAreaPosition
        var centered: Bool
    }

    private static func prepare(_ track: Track, rate: FrameRate) -> [Cue] {
        func frame(_ t: Timecode) -> Int {
            t.frameRate == rate ? Int(t.totalFrames) : Int(Timecode.fromSeconds(t.seconds, frameRate: rate, rounding: .nearest).totalFrames)
        }
        return track.subtitles.sorted { $0.startTime < $1.startTime }.compactMap { sub in
            let lines: [[Run]] = sub.textBlocks.map { block in
                block.segments.map {
                    Run(text: $0.text.replacingOccurrences(of: "\n", with: " "),
                        italic: $0.style.contains(.italic), underline: $0.style.contains(.underline), color: $0.color)
                }
            }.filter { !$0.map(\.text).joined().trimmingCharacters(in: .whitespaces).isEmpty }
            guard !lines.isEmpty else { return nil }
            var vertical = SafeAreaPosition.bottom
            if case .safeArea(let p) = sub.verticalPosition { vertical = p }
            return Cue(start: frame(sub.startTime), end: max(frame(sub.endTime), frame(sub.startTime) + 1),
                       lines: lines, vertical: vertical, centered: sub.alignment != .left)
        }
    }

    // MARK: Scheduling

    private struct Item {
        var length: Int
        var deadline: Int          // exclusive end slot
        var tag: Int
    }

    /// Start slot per item tag.
    private static func schedule(_ items: [Item]) -> [Int: Int] {
        let sorted = items.sorted { ($0.deadline, $0.tag) < ($1.deadline, $1.tag) }
        var starts: [Int: Int] = [:]
        var limit = Int.max
        for item in sorted.reversed() {
            let start = min(item.deadline, limit) - item.length
            starts[item.tag] = start
            limit = start
        }
        var cursor = 0
        for item in sorted {
            let start = max(starts[item.tag]!, cursor)
            starts[item.tag] = start
            cursor = start + item.length
        }
        return starts
    }

    // MARK: CEA-608

    private static let pacTable: [Int: (UInt8, UInt8)] = [
        1: (0x11, 0x40), 2: (0x11, 0x60), 3: (0x12, 0x40), 4: (0x12, 0x60), 5: (0x15, 0x40),
        6: (0x15, 0x60), 7: (0x16, 0x40), 8: (0x16, 0x60), 9: (0x17, 0x40), 10: (0x17, 0x60),
        11: (0x10, 0x40), 12: (0x13, 0x40), 13: (0x13, 0x60), 14: (0x14, 0x40), 15: (0x14, 0x60),
    ]

    private struct PairPacker {
        var out: [(UInt8, UInt8)] = []
        var pending: UInt8?

        mutating func char(_ b: UInt8) {
            if let p = pending { out.append((p, b)); pending = nil } else { pending = b }
        }

        mutating func command(_ hi: UInt8, _ lo: UInt8, doubled: Bool) {
            flush()
            out.append((hi, lo))
            if doubled { out.append((hi, lo)) }
        }

        mutating func flush() {
            if let p = pending { out.append((p, 0)); pending = nil }
        }
    }

    private static func pairs608(_ cue: Cue) -> [(UInt8, UInt8)] {
        var p = PairPacker()
        p.command(0x14, 0x20, doubled: true)        // RCL
        p.command(0x14, 0x2E, doubled: true)        // ENM

        let lines = Array(cue.lines.prefix(15))
        let n = lines.count
        let firstRow: Int
        switch cue.vertical {
        case .top: firstRow = 1
        case .center: firstRow = max(1, 8 - n / 2)
        case .bottom: firstRow = 16 - n
        }

        for (i, rawRuns) in lines.enumerated() {
            let runs = absorbBoundarySpaces(rawRuns)
            let row = min(15, firstRow + i)
            let width = min(32, runs.reduce(0) { $0 + $1.text.count } + max(0, runs.count - 1) + 1)
            let col = cue.centered ? max(0, (32 - width) / 2) : 0
            let indent = min(28, (col / 4) * 4)
            let (hi, base) = pacTable[row]!
            let first = runs[0]
            let plain = !first.italic && CEACharset.nearestColorIndex(first.color) == 0
            let attr = UInt8(8 + indent / 4)
            p.command(hi, base | (attr << 1) | (plain && first.underline ? 1 : 0), doubled: true)

            var column = indent
            for (r, run) in runs.enumerated() {
                if r > 0 || !plain {
                    let a = run.italic ? 7 : CEACharset.nearestColorIndex(run.color)
                    p.command(0x11, UInt8(0x20 + a * 2) | (run.underline ? 1 : 0), doubled: false)
                    column += 1
                }
                for ch in run.text {
                    guard column < 32 else { break }
                    switch CEACharset.reverse608[ch] {
                    case .basic(let b)?: p.char(b); column += 1
                    case .special(let b)?: p.command(0x11, b, doubled: false); column += 1
                    case .extended(let h, let l)?:
                        p.char(placeholder(for: ch))
                        p.command(h, l, doubled: false)
                        column += 1
                    case nil: p.char(0x3F); column += 1
                    }
                }
            }
        }
        p.command(0x14, 0x2F, doubled: true)        // EOC
        return p.out
    }

    /// A mid-row style code occupies a column and displays as a space, so a space
    /// already sitting at a style boundary is the code's, not an extra one.
    private static func absorbBoundarySpaces(_ runs: [Run]) -> [Run] {
        var out = runs
        for r in 1..<max(1, out.count) {
            if out[r - 1].text.hasSuffix(" ") { out[r - 1].text.removeLast() }
            else if out[r].text.hasPrefix(" ") { out[r].text.removeFirst() }
        }
        return out
    }

    /// The plain letter an old decoder shows in place of an extended character.
    private static func placeholder(for ch: Character) -> UInt8 {
        for scalar in String(ch).decomposedStringWithCanonicalMapping.unicodeScalars where scalar.isASCII && scalar.value >= 0x20 {
            return UInt8(scalar.value)
        }
        return 0x20
    }

    private static func place608(_ cues: [Cue], into out: inout [Int: (UInt8, UInt8)]) {
        var items: [Item] = []
        var streams: [Int: [(UInt8, UInt8)]] = [:]
        for (i, cue) in cues.enumerated() {
            let pairs = pairs608(cue)
            streams[i * 2] = pairs
            items.append(Item(length: pairs.count, deadline: cue.start + 2, tag: i * 2))
            // EDM only when nothing follows within a few frames; the next EOC clears the screen itself.
            let next = i + 1 < cues.count ? cues[i + 1].start : Int.max
            if next - cue.end > 4 {
                streams[i * 2 + 1] = [(0x14, 0x2C), (0x14, 0x2C)]
                items.append(Item(length: 2, deadline: cue.end + 2, tag: i * 2 + 1))
            }
        }
        let starts = schedule(items)
        for (tag, pairs) in streams {
            for (j, p) in pairs.enumerated() { out[starts[tag]! + j] = p }
        }
    }

    // MARK: CEA-708

    private static func atoms708(_ cue: Cue, window w: Int) -> (load: [[UInt8]], show: [[UInt8]], hide: [[UInt8]]) {
        let lines = Array(cue.lines.prefix(15))
        let maxLen = lines.map { $0.reduce(0) { $0 + $1.text.count } }.max() ?? 1
        let cols = min(42, max(1, maxLen))
        let anchorV: UInt8, point: UInt8
        switch (cue.vertical, cue.centered) {
        case (.top, true): anchorV = 8; point = 1
        case (.top, false): anchorV = 8; point = 0
        case (.center, true): anchorV = 50; point = 4
        case (.center, false): anchorV = 50; point = 3
        case (.bottom, true): anchorV = 92; point = 7
        case (.bottom, false): anchorV = 92; point = 6
        }
        var load: [[UInt8]] = []
        load.append([0x98 + UInt8(w), 0x18 | UInt8(w & 7), 0x80 | anchorV, cue.centered ? 50 : 10,
                     point << 4 | UInt8(lines.count - 1), UInt8(cols - 1), 0x09])
        load.append([0x97, 0xC0, 0x00, cue.centered ? 0x0E : 0x0C, 0x00])      // SWA: justify, scroll up

        var italic = false, underline = false
        var color: TextColor? = nil
        for (i, runs) in lines.enumerated() {
            if i > 0 { load.append([0x0D]) }
            for run in runs {
                if run.italic != italic || run.underline != underline {
                    load.append([0x90, 0x05, (run.italic ? 0x80 : 0) | (run.underline ? 0x40 : 0)])
                    italic = run.italic
                    underline = run.underline
                }
                if run.color != color {
                    let q = { (v: UInt8) -> UInt8 in UInt8(min(3, (Int(v) + 42) / 85)) }
                    let c = run.color.map { q($0.r) << 4 | q($0.g) << 2 | q($0.b) } ?? 0x3F
                    load.append([0x91, c, 0x00, 0x00])
                    color = run.color
                }
                for ch in run.text { if let a = atom708(ch) { load.append(a) } }
            }
        }
        let mask = UInt8(1 << w)
        return (load, [[0x89, mask]], [[0x8A, mask], [0x8C, mask]])
    }

    private static func atom708(_ ch: Character) -> [UInt8]? {
        if ch == "♪" { return [0x7F] }
        if let a = ch.asciiValue, a >= 0x20, a < 0x7F { return [a] }
        if let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, s.value >= 0xA0, s.value <= 0xFF { return [UInt8(s.value)] }
        if let g = CEACharset.g2Reverse[ch] { return [0x10, g] }
        let fallback = placeholder(for: ch)
        return fallback != 0x20 || ch.isWhitespace ? [fallback] : nil
    }

    /// Service blocks (≤ 31 bytes, whole commands) gathered into packets of ≤ 127 data bytes.
    private static func packets(from atoms: [[UInt8]]) -> [[UInt8]] {
        var blocks: [[UInt8]] = []
        var cur: [UInt8] = []
        func flush() { if !cur.isEmpty { blocks.append([UInt8(0x20 | cur.count)] + cur); cur = [] } }
        for a in atoms {
            if cur.count + a.count > 31 { flush() }
            cur += a
        }
        flush()
        var out: [[UInt8]] = []
        var body: [UInt8] = []
        for b in blocks {
            if body.count + b.count > 127 { out.append(body); body = [] }
            body += b
        }
        if !body.isEmpty { out.append(body) }
        return out
    }

    private static func place708(_ cues: [Cue], slotsPerFrame k: Int, into out: inout [Int: CCTriplet]) {
        struct Message { var packets: [[UInt8]]; var pairs: Int }
        var items: [Item] = []
        var messages: [Int: Message] = [:]

        func add(_ atoms: [[UInt8]], tag: Int, deadlineFrame: Int) {
            let p = packets(from: atoms)
            let pairs = p.reduce(0) { $0 + (1 + $1.count + 1) / 2 }
            messages[tag] = Message(packets: p, pairs: pairs)
            items.append(Item(length: pairs, deadline: deadlineFrame * k, tag: tag))
        }
        for (i, cue) in cues.enumerated() {
            let a = atoms708(cue, window: i % 8)
            add(a.load, tag: i * 3, deadlineFrame: cue.start)
            add(a.show, tag: i * 3 + 1, deadlineFrame: cue.start + 1)
            add(a.hide, tag: i * 3 + 2, deadlineFrame: cue.end + 1)
        }
        let starts = schedule(items)

        var sequence: UInt8 = 0
        for tag in messages.keys.sorted(by: { starts[$0]! < starts[$1]! }) {
            var slot = starts[tag]!
            for body in messages[tag]!.packets {
                var padded = body
                if (1 + padded.count) % 2 == 1 { padded.append(0x00) }
                let total = 1 + padded.count
                let header = (sequence & 3) << 6 | UInt8((total / 2) & 0x3F)       // 128 bytes encodes as 0
                sequence = (sequence + 1) & 3
                let bytes = [header] + padded
                for j in stride(from: 0, to: bytes.count, by: 2) {
                    out[slot] = CCTriplet(valid: true, type: j == 0 ? 3 : 2, d1: bytes[j], d2: bytes[j + 1])
                    slot += 1
                }
            }
        }
    }
}
