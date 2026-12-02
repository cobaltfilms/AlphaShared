import Foundation
import AlphaSubCore

// MARK: - CEA-708 (DTVCC) decoder
//
// Reassembles DTVCC packets from type 2/3 triplets, splits them into service
// blocks and runs each service through its own window state machine. Windows,
// pen attributes (italics, underline, foreground colour), roll-up scrolling and
// the Latin character sets are honoured; fills, borders, effects and fonts are
// parsed and skipped, because the subtitle model has nowhere to put them.

final class CEA708Decoder {

    private var packet: [UInt8] = []
    private var expected = 0
    private var services: [Int: Service] = [:]

    /// Service numbers that produced any cue, ascending.
    func subtitles() -> [(service: Int, cues: [Subtitle])] {
        services.keys.sorted().compactMap { n in
            let cues = services[n]!.builder.subtitles
            return cues.isEmpty ? nil : (n, cues)
        }
    }

    func finish(at now: Timecode) {
        for s in services.values { s.builder.finish(now, s.snapshot()) }
    }

    // MARK: Packet assembly

    func feed(_ t: CCTriplet, at now: Timecode) {
        guard t.valid else { return }
        if t.type == 3 {
            packet = [t.d1, t.d2]
            let code = Int(t.d1 & 0x3F)
            expected = code == 0 ? 128 : code * 2
        } else if t.type == 2, !packet.isEmpty {
            packet += [t.d1, t.d2]
        } else {
            return
        }
        if packet.count >= expected {
            process(Array(packet.prefix(expected)), now)
            packet = []
        }
    }

    private func process(_ p: [UInt8], _ now: Timecode) {
        var i = 1
        while i < p.count {
            let header = p[i]
            if header == 0 { return }
            var number = Int(header >> 5)
            let size = Int(header & 0x1F)
            i += 1
            if number == 7 {
                guard i < p.count else { return }
                number = Int(p[i] & 0x3F)
                i += 1
            }
            guard i + size <= p.count else { return }
            let service = services[number] ?? Service(frameRate: now.frameRate)
            services[number] = service
            service.run(Array(p[i..<(i + size)]), now)
            i += size
        }
    }

    // MARK: Service

    private final class Service {
        struct Pen {
            var italic = false
            var underline = false
            var color: TextColor?
        }

        struct Window {
            var visible = false
            var rows = 1
            var cols = 32
            var anchorV = 0
            var relative = true
            var anchorPoint = 7
            var cells: [[CaptionCell?]] = [[]]
            var penRow = 0
            var penCol = 0
            var pen = Pen()

            init(rows: Int, cols: Int) {
                self.rows = rows
                self.cols = cols
                cells = Array(repeating: Array(repeating: nil, count: cols), count: rows)
            }

            mutating func clear() {
                cells = Array(repeating: Array(repeating: nil, count: cols), count: rows)
                penRow = 0
                penCol = 0
            }
        }

        let builder = CaptionCueBuilder()
        private var windows: [Window?] = Array(repeating: nil, count: 8)
        private var currentWindow: Int?
        private var now: Timecode

        init(frameRate: FrameRate) {
            now = Timecode(totalFrames: 0, frameRate: frameRate)
        }

        func snapshot() -> CaptionSnapshot {
            var raw: [(y: Double, cells: [CaptionCell])] = []
            for case let w? in windows where w.visible {
                let rowH = 1.0 / 15.0
                var top = w.relative ? Double(w.anchorV) / 99.0 : Double(w.anchorV) / 74.0
                switch w.anchorPoint {
                case 6, 7, 8: top -= Double(w.rows) * rowH
                case 3, 4, 5: top -= Double(w.rows) * rowH / 2
                default: break
                }
                for (r, cells) in w.cells.enumerated() {
                    let y = min(1, max(0, top + (Double(r) + 0.5) * rowH))
                    raw.append((y, cells.map { $0 ?? CaptionCell(ch: " ") }))
                }
            }
            return CaptionSnapshot(rows: raw)
        }

        /// Runs `body`, closing the cue on screen if it changed what is visible.
        private func major(_ body: () -> Void) {
            let pre = snapshot()
            body()
            builder.transition(now, from: pre, to: snapshot())
        }

        // MARK: Interpreter

        func run(_ b: [UInt8], _ time: Timecode) {
            now = time
            var i = 0
            func take(_ n: Int) -> [UInt8]? {
                guard i + n <= b.count else { i = b.count; return nil }
                defer { i += n }
                return Array(b[i..<(i + n)])
            }
            while i < b.count {
                let c = b[i]
                i += 1
                switch c {
                case 0x00, 0x03: break                               // NUL, ETX
                case 0x08: backspace()
                case 0x0C: major { clearCurrent() }                  // FF
                case 0x0D: carriageReturn()
                case 0x0E: horizontalCarriageReturn()
                case 0x10:                                           // EXT1
                    guard let e = take(1)?.first else { break }
                    switch e {
                    case 0x00...0x07: break
                    case 0x08...0x0F: _ = take(1)
                    case 0x10...0x17: _ = take(2)
                    case 0x18...0x1F: _ = take(3)
                    case 0x20...0x7F: write(CEACharset.g2[e] ?? "_")
                    case 0x80...0x87: _ = take(4)
                    case 0x88...0x8F: _ = take(5)
                    case 0x90...0x9F: if let n = take(1)?.first { _ = take(Int(n & 0x3F)) }
                    default: write("?")
                    }
                case 0x11...0x17: _ = take(1)
                case 0x18...0x1F: _ = take(2)
                case 0x20...0x7E: write(Character(UnicodeScalar(c)))
                case 0x7F: write("♪")
                case 0x80...0x87: currentWindow = windows[Int(c - 0x80)] != nil ? Int(c - 0x80) : currentWindow
                case 0x88: if let m = take(1)?.first { major { for w in 0..<8 where m & (1 << w) != 0 { windows[w]?.clear() } } }
                case 0x89: if let m = take(1)?.first { major { setVisible(m, .show) } }
                case 0x8A: if let m = take(1)?.first { major { setVisible(m, .hide) } }
                case 0x8B: if let m = take(1)?.first { major { setVisible(m, .toggle) } }
                case 0x8C:
                    if let m = take(1)?.first {
                        major {
                            for w in 0..<8 where m & (1 << w) != 0 {
                                windows[w] = nil
                                if currentWindow == w { currentWindow = nil }
                            }
                        }
                    }
                case 0x8D: _ = take(1)                               // DLY
                case 0x8E: break                                     // DLC
                case 0x8F: major { windows = Array(repeating: nil, count: 8); currentWindow = nil }
                case 0x90:                                           // SPA
                    if let p = take(2), let w = currentWindow {
                        windows[w]?.pen.italic = p[1] & 0x80 != 0
                        windows[w]?.pen.underline = p[1] & 0x40 != 0
                    }
                case 0x91:                                           // SPC
                    if let p = take(3), let w = currentWindow {
                        let r = Int((p[0] >> 4) & 3), g = Int((p[0] >> 2) & 3), bl = Int(p[0] & 3)
                        windows[w]?.pen.color = (r == 3 && g == 3 && bl == 3) ? nil
                            : TextColor(r: UInt8(r * 85), g: UInt8(g * 85), b: UInt8(bl * 85))
                    }
                case 0x92:                                           // SPL
                    if let p = take(2), let w = currentWindow, let win = windows[w] {
                        windows[w]?.penRow = min(Int(p[0] & 0x0F), win.rows - 1)
                        windows[w]?.penCol = min(Int(p[1] & 0x3F), win.cols - 1)
                    }
                case 0x97: _ = take(4)                               // SWA
                case 0x98...0x9F:                                    // DF0…DF7
                    if let p = take(6) { define(Int(c - 0x98), p) }
                case 0xA0...0xFF: write(Character(UnicodeScalar(c)))
                default: break
                }
            }
        }

        // MARK: Windows

        private func define(_ id: Int, _ p: [UInt8]) {
            let visible = p[0] & 0x20 != 0
            let rows = Int(p[3] & 0x0F) + 1
            let cols = Int(p[4] & 0x3F) + 1
            major {
                var w = windows[id] ?? Window(rows: rows, cols: cols)
                if windows[id] != nil, w.rows != rows || w.cols != cols {
                    var resized = Window(rows: rows, cols: cols)
                    for r in 0..<min(rows, w.rows) { for x in 0..<min(cols, w.cols) { resized.cells[r][x] = w.cells[r][x] } }
                    resized.pen = w.pen
                    resized.penRow = min(w.penRow, rows - 1)
                    resized.penCol = min(w.penCol, cols - 1)
                    w = resized
                }
                w.visible = visible
                w.relative = p[1] & 0x80 != 0
                w.anchorV = Int(p[1] & 0x7F)
                w.anchorPoint = Int(p[3] >> 4)
                windows[id] = w
                currentWindow = id
            }
        }

        private enum Visibility { case show, hide, toggle }

        private func setVisible(_ mask: UInt8, _ v: Visibility) {
            for w in 0..<8 where mask & (1 << w) != 0 {
                guard windows[w] != nil else { continue }
                switch v {
                case .show: windows[w]?.visible = true
                case .hide: windows[w]?.visible = false
                case .toggle: windows[w]?.visible.toggle()
                }
            }
        }

        private func clearCurrent() {
            if let w = currentWindow { windows[w]?.clear() }
        }

        // MARK: Text

        private func write(_ ch: Character) {
            guard let id = currentWindow, var w = windows[id] else { return }
            if w.penCol < w.cols, w.penRow < w.rows {
                w.cells[w.penRow][w.penCol] = CaptionCell(ch: ch, italic: w.pen.italic, underline: w.pen.underline, color: w.pen.color)
                w.penCol += 1
            }
            windows[id] = w
            if w.visible { builder.appended(now, snapshot()) }
        }

        private func backspace() {
            guard let id = currentWindow, var w = windows[id], w.penCol > 0 else { return }
            w.penCol -= 1
            w.cells[w.penRow][w.penCol] = nil
            windows[id] = w
        }

        private func horizontalCarriageReturn() {
            guard let id = currentWindow, var w = windows[id] else { return }
            w.cells[w.penRow] = Array(repeating: nil, count: w.cols)
            w.penCol = 0
            windows[id] = w
        }

        private func carriageReturn() {
            guard let id = currentWindow, let w = windows[id] else { return }
            if w.penRow + 1 < w.rows {
                windows[id]?.penRow += 1
                windows[id]?.penCol = 0
                return
            }
            // Past the last row: the window scrolls up.
            major {
                guard var win = windows[id] else { return }
                win.cells.removeFirst()
                win.cells.append(Array(repeating: nil, count: win.cols))
                win.penCol = 0
                windows[id] = win
            }
        }
    }
}
