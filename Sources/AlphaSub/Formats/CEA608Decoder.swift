import Foundation
import AlphaSubCore

// MARK: - CEA-608 decoder
//
// One decoder per field. It tracks both data channels of the field (CC1/CC2 on
// field 1, CC3/CC4 on field 2) and the three caption styles: pop-on, roll-up
// and paint-on. Text-mode channels (T1…T4) are recognised and ignored.
// A cue is whatever was on screen between two visible changes.

final class CEA608Decoder {

    private struct Memory {
        var rows: [[CaptionCell?]] = Array(repeating: Array(repeating: nil, count: 32), count: 15)
    }

    private enum Mode: Equatable { case none, popOn, rollUp(Int), paintOn }

    private struct Channel {
        var displayed = Memory()
        var hidden = Memory()
        var mode: Mode = .none
        var textMode = false
        var row = 14
        var col = 0
        var italic = false
        var underline = false
        var color: TextColor?
        let builder = CaptionCueBuilder()
    }

    private var channels = [Channel(), Channel()]
    private var current = 0
    private var last: (UInt8, UInt8)?

    /// Cues for data channel `index` (0 = CC1/CC3, 1 = CC2/CC4).
    func subtitles(channel index: Int) -> [Subtitle] { channels[index].builder.subtitles }

    func finish(at now: Timecode) {
        for i in 0..<2 { channels[i].builder.finish(now, snapshot(channels[i])) }
    }

    // MARK: Feed

    func feed(_ d1: UInt8, _ d2: UInt8, at now: Timecode) {
        let b1 = d1 & 0x7F, b2 = d2 & 0x7F
        if b1 == 0 && b2 == 0 { return }
        if b1 >= 0x10 && b1 <= 0x1F {
            let base = b1 & 0xF7
            // Characters sent as 2-byte codes repeat legitimately ("♪♪"); commands do not.
            let isChar = base == 0x12 || base == 0x13 || (base == 0x11 && b2 >= 0x30)
            if isChar {
                last = nil
            } else {
                if let l = last, l.0 == b1, l.1 == b2 { last = nil; return }
                last = (b1, b2)
            }
            control(b1, b2, now)
        } else if b1 >= 0x20 {
            last = nil
            put(CEACharset.basic608(b1), now)
            if b2 >= 0x20 { put(CEACharset.basic608(b2), now) }
        } else {
            last = nil
        }
    }

    // MARK: Commands

    private static let pacRows: [UInt8: (Int, Int)] = [
        0x11: (1, 2), 0x12: (3, 4), 0x15: (5, 6), 0x16: (7, 8), 0x17: (9, 10),
        0x10: (11, 11), 0x13: (12, 13), 0x14: (14, 15),
    ]

    private func control(_ b1: UInt8, _ b2: UInt8, _ now: Timecode) {
        let hi = b1 & 0xF7
        current = (b1 & 0x08) != 0 ? 1 : 0

        if b2 >= 0x40, let rows = Self.pacRows[hi] {
            let row = (b2 >= 0x60 ? rows.1 : rows.0) - 1
            let attr = Int((b2 >> 1) & 0x0F)
            var c = channels[current]
            if case .rollUp(let n) = c.mode { c.row = max(row, n - 1) } else { c.row = row }
            c.underline = b2 & 1 != 0
            if attr >= 8 {
                c.col = min((attr - 8) * 4, 31)
                c.italic = false
                c.color = nil
            } else {
                c.col = 0
                c.italic = attr == 7
                c.color = attr < 7 ? CEACharset.colors[attr] : nil
            }
            channels[current] = c
            return
        }

        switch (hi, b2) {
        case (0x11, 0x20...0x2F):                       // mid-row code
            let attr = Int((b2 - 0x20) >> 1)
            channels[current].italic = attr == 7
            channels[current].color = attr < 7 ? CEACharset.colors[attr] : nil
            channels[current].underline = b2 & 1 != 0
            put(" ", now)
        case (0x11, 0x30...0x3F):
            put(CEACharset.special608[Int(b2 - 0x30)], now)
        case (0x12, 0x20...0x3F):
            channels[current].col = max(0, channels[current].col - 1)
            put(CEACharset.extended608A[Int(b2 - 0x20)], now)
        case (0x13, 0x20...0x3F):
            channels[current].col = max(0, channels[current].col - 1)
            put(CEACharset.extended608B[Int(b2 - 0x20)], now)
        case (0x17, 0x21...0x23):                       // tab offsets
            channels[current].col = min(31, channels[current].col + Int(b2 - 0x20))
        case (0x14, 0x20...0x2F), (0x15, 0x20...0x2F):
            misc(b2, now)
        default:
            break
        }
    }

    private func misc(_ code: UInt8, _ now: Timecode) {
        switch code {
        case 0x20:                                      // RCL
            channels[current].mode = .popOn
            channels[current].textMode = false
        case 0x21:                                      // BS
            if channels[current].col > 0 {
                channels[current].col -= 1
                write(nil, now, advance: false)
            }
        case 0x24:                                      // DER
            let c = channels[current]
            for x in c.col..<32 { setCell(nil, row: c.row, col: x) }
        case 0x25, 0x26, 0x27:                          // RU2…RU4
            let n = Int(code - 0x23)
            transition(now) { c in
                if case .rollUp = c.mode {} else {
                    c.displayed = Memory()
                    c.hidden = Memory()
                    c.row = 14
                }
                c.mode = .rollUp(n)
                c.textMode = false
                c.col = 0
            }
        case 0x29:                                      // RDC
            channels[current].mode = .paintOn
            channels[current].textMode = false
        case 0x2A, 0x2B:                                // TR / RTD: text mode
            channels[current].textMode = true
        case 0x2C:                                      // EDM
            transition(now) { $0.displayed = Memory() }
        case 0x2D:                                      // CR
            transition(now) { c in
                guard case .rollUp(let n) = c.mode else { return }
                let base = c.row
                let top = max(0, base - n + 1)
                if top < base { for r in top..<base { c.displayed.rows[r] = c.displayed.rows[r + 1] } }
                c.displayed.rows[base] = Array(repeating: nil, count: 32)
                c.col = 0
            }
        case 0x2E:                                      // ENM
            channels[current].hidden = Memory()
        case 0x2F:                                      // EOC
            transition(now) { c in
                swap(&c.displayed, &c.hidden)
                c.mode = .popOn
                c.textMode = false
            }
        default:
            break
        }
    }

    // MARK: Text

    private func put(_ ch: Character?, _ now: Timecode) {
        guard let ch = ch else { return }
        write(ch, now, advance: true)
    }

    private func write(_ ch: Character?, _ now: Timecode, advance: Bool) {
        let c = channels[current]
        guard !c.textMode, c.mode != .none else { return }
        let cell = ch.map { CaptionCell(ch: $0, italic: c.italic, underline: c.underline, color: c.color) }
        setCell(cell, row: c.row, col: c.col)
        if advance, channels[current].col < 31 { channels[current].col += 1 }
        if c.mode != .popOn {
            channels[current].builder.appended(now, snapshot(channels[current]))
        }
    }

    private func setCell(_ cell: CaptionCell?, row: Int, col: Int) {
        guard row >= 0, row < 15, col >= 0, col < 32 else { return }
        if channels[current].mode == .popOn {
            channels[current].hidden.rows[row][col] = cell
        } else {
            channels[current].displayed.rows[row][col] = cell
        }
    }

    // MARK: Snapshots

    private func snapshot(_ c: Channel) -> CaptionSnapshot {
        CaptionSnapshot(rows: c.displayed.rows.enumerated().map { r, cells in
            (y: (Double(r) + 0.5) / 15.0, cells: cells.map { $0 ?? CaptionCell(ch: " ") })
        })
    }

    private func transition(_ now: Timecode, _ body: (inout Channel) -> Void) {
        let pre = snapshot(channels[current])
        body(&channels[current])
        channels[current].builder.transition(now, from: pre, to: snapshot(channels[current]))
    }
}
