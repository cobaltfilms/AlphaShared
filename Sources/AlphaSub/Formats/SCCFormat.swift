import Foundation
import AlphaSubCore

// MARK: - SCC Importer

/// Scenarist Closed Captions (CEA-608) format importer.
/// Parses the SCC V1.0 text format with timestamped hex word pairs.
public struct SCCImporter: FormatImporter {
    public static let formatID = FormatID.scc
    public static let formatName = String(localized: "SCC (CEA-608 Closed Captions)")
    public static let fileExtensions = ["scc"]

    public static func canImport(_ data: Data) -> Bool {
        guard let str = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        else { return false }
        return str.contains("Scenarist_SCC") || str.contains("CAPTION")
    }

    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        let opts = options ?? ImportOptions()
        guard let str = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
        else {
            throw FormatError.unsupportedEncoding("Cannot decode SCC data")
        }

        let frameRate = opts.targetFrameRate ?? .fps29_97_ndf
        let lines = str
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")

        var subtitles: [Subtitle] = []
        var currentText = ""
        var currentStyle: TextStyle = []
        var inCaption = false
        var startTime: Timecode?
        var lastEndTime: Timecode?

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Scenarist_SCC") || trimmed.isEmpty { continue }

            let parts = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
            guard let timecodeStr = parts.first else { continue }

            guard let tc = parseSCCTimecode(timecodeStr, frameRate: frameRate) else { continue }

            var hexWords: [UInt16] = []
            for part in parts.dropFirst() {
                if let val = UInt16(part, radix: 16) {
                    hexWords.append(val)
                }
            }

            var i = 0
            while i < hexWords.count {
                let word = hexWords[i]

                if isPreambleAddressCode(word) {
                    i += 1
                    continue
                }

                if isControlCode(word) {
                    let lo = UInt8(word & 0xFF)
                    switch lo {
                    case 0x14, 0x1C, 0x15, 0x1D:
                        break
                    case 0x20:
                        if !currentText.isEmpty || inCaption {
                            flushCaption(&subtitles, &currentText, &inCaption, &startTime, endTime: tc, lastEndTime: &lastEndTime)
                        }
                        inCaption = true
                        if startTime == nil { startTime = tc }
                        i += 1
                        continue
                    case 0x21:
                        if !currentText.isEmpty || inCaption {
                            flushCaption(&subtitles, &currentText, &inCaption, &startTime, endTime: tc, lastEndTime: &lastEndTime)
                        }
                        inCaption = true
                        currentStyle.insert(.italic)
                        if startTime == nil && !inCaption { startTime = tc }
                        i += 1
                        continue
                    case 0x29:
                        currentStyle.remove(.italic)
                        i += 1
                        continue
                    case 0x2A:
                        flushCaption(&subtitles, &currentText, &inCaption, &startTime, endTime: tc, lastEndTime: &lastEndTime)
                        i += 1
                        continue
                    case 0x2B:
                        flushCaption(&subtitles, &currentText, &inCaption, &startTime, endTime: tc, lastEndTime: &lastEndTime)
                        i += 1
                        continue
                    default:
                        i += 1
                        continue
                    }
                    i += 1
                    continue
                }

                if isMidRowCode(word) {
                    let channel = (word >> 8) & 0x01
                    let lo = UInt8(word & 0xFF)
                    if lo == 0x2E {
                        i += 1
                        continue
                    }
                    var newStyle: TextStyle = []
                    switch lo {
                    case 0x2D: newStyle.insert(.italic)
                    case 0x2E: newStyle = [.italic, .underline]
                    default: break
                    }
                    if channel == 0 {
                        if !currentText.isEmpty {
                            flushCaption(&subtitles, &currentText, &inCaption, &startTime, endTime: tc, lastEndTime: &lastEndTime)
                        }
                        currentStyle = newStyle
                        inCaption = true
                        if startTime == nil { startTime = tc }
                    }
                    i += 1
                    continue
                }

                let hi = UInt8((word >> 8) & 0xFF)
                let lo = UInt8(word & 0xFF)

                if hi >= 0x20 && lo >= 0x20 {
                    let ch1 = cea608ToUnicode(hi)
                    let ch2 = cea608ToUnicode(lo)

                    if !inCaption {
                        inCaption = true
                        startTime = tc
                    }

                    if ch1 != "\u{00}" { currentText.append(ch1) }
                    if ch2 != "\u{00}" { currentText.append(ch2) }
                    i += 1
                    continue
                }

                i += 1
            }
        }

        if !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let start = startTime {
            let end = lastEndTime ?? start
            subtitles.append(Subtitle(
                startTime: start,
                endTime: end,
                textBlocks: parseSCCText(currentText, style: currentStyle),
                verticalPosition: .safeArea(.bottom)
            ))
        }

        return [Track(
            name: "SCC Import",
            language: opts.defaultLanguage ?? "",
            subtitles: subtitles,
            formatOrigin: "scc",
            frameRate: opts.targetFrameRate ?? .fps29_97_ndf
        )]
    }

    // MARK: - SCC Parsing Helpers

    private static func parseSCCTimecode(_ str: String, frameRate: FrameRate) -> Timecode? {
        // Keep digits AND separators when trimming stray characters. The old
        // set omitted digits, so "00:00:01:00" trimmed to ":00:01:" and every
        // timecode parsed to nil — SCC import returned empty tracks.
        let s = str.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789:;,.").inverted)
        let parts = s.components(separatedBy: CharacterSet(charactersIn: ":;,."))
        guard parts.count == 4,
              let h = Int(parts[0]), let m = Int(parts[1]),
              let sec = Int(parts[2]), let f = Int(parts[3])
        else { return nil }
        return Timecode(h: h, m: m, s: sec, f: f, frameRate: frameRate)
    }

    private static func isPreambleAddressCode(_ word: UInt16) -> Bool {
        let hi = UInt8((word >> 8) & 0xFF)
        let lo = UInt8(word & 0xFF)
        if (hi >= 0x10 && hi <= 0x17) && (lo >= 0x40 && lo <= 0x5F) { return true }
        if (hi >= 0x18 && hi <= 0x1F) && (lo >= 0x40 && lo <= 0x5F) { return true }
        return false
    }

    private static func isControlCode(_ word: UInt16) -> Bool {
        let hi = UInt8((word >> 8) & 0xFF)
        let lo = UInt8(word & 0xFF)
        if hi == 0x14 || hi == 0x1C || hi == 0x15 || hi == 0x1D {
            return lo >= 0x20 && lo <= 0x2F
        }
        return false
    }

    private static func isMidRowCode(_ word: UInt16) -> Bool {
        let hi = UInt8((word >> 8) & 0xFF)
        let lo = UInt8(word & 0xFF)
        if (hi >= 0x10 && hi <= 0x17) && lo == 0x2D { return true }
        if (hi >= 0x18 && hi <= 0x1F) && lo == 0x2D { return true }
        if (hi >= 0x10 && hi <= 0x17) && lo == 0x2E { return true }
        if (hi >= 0x18 && hi <= 0x1F) && lo == 0x2E { return true }
        return false
    }

    private static func cea608ToUnicode(_ byte: UInt8) -> Character {
        switch byte {
        case 0x20: return " "
        case 0x21: return "!"
        case 0x22: return "\""
        case 0x23: return "#"
        case 0x24: return "$"
        case 0x25: return "%"
        case 0x26: return "&"
        case 0x27: return "'"
        case 0x28: return "("
        case 0x29: return ")"
        case 0x2A: return "*"
        case 0x2B: return "+"
        case 0x2C: return ","
        case 0x2D: return "-"
        case 0x2E: return "."
        case 0x2F: return "/"
        case 0x30...0x39: return Character(UnicodeScalar(byte))
        case 0x3A: return ":"
        case 0x3B: return ";"
        case 0x3C: return "<"
        case 0x3D: return "="
        case 0x3E: return ">"
        case 0x3F: return "?"
        case 0x40...0x5A: return Character(UnicodeScalar(byte))
        case 0x5B: return "á"
        case 0x5C: return "é"
        case 0x5D: return "í"
        case 0x5E: return "ó"
        case 0x5F: return "ú"
        case 0x60...0x7A: return Character(UnicodeScalar(byte))
        case 0x7B: return "ç"
        case 0x7C: return "÷"
        case 0x7D: return "Ñ"
        case 0x7E: return "ñ"
        case 0x7F: return "█"
        default: return "\u{00}"
        }
    }

    private static func parseSCCText(_ raw: String, style: TextStyle, isOffScreen: Bool = false) -> [TextBlock] {
        let lines = raw.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return lines.map { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if style.contains(.italic) && !trimmed.isEmpty {
                return TextBlock(segments: [TextSegment(text: trimmed, style: style)])
            }
            return TextBlock(segments: [TextSegment(text: trimmed)])
        }
    }

    private static func flushCaption(
        _ subtitles: inout [Subtitle],
        _ currentText: inout String,
        _ inCaption: inout Bool,
        _ startTime: inout Timecode?,
        endTime: Timecode,
        lastEndTime: inout Timecode?,
        currentStyle: TextStyle = [],
        isOffScreen: Bool = false
    ) {
        let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, let start = startTime {
            var sub = Subtitle(
                startTime: start,
                endTime: endTime,
                textBlocks: parseSCCText(currentText, style: currentStyle),
                verticalPosition: isOffScreen ? .safeArea(.top) : .safeArea(.bottom)
            )
            // SDH: Mark italic/off-screen captions as off-screen speech
            if currentStyle.contains(.italic) { sub.isOffSpeech = true }
            // SDH: Detect music indicators (♪ pattern)
            let text = sub.plainText.lowercased()
            if text.contains("♪") || text.hasPrefix("(music") || text.contains("music ") || text.hasSuffix("music)") {
                sub.isMusic = true
            }
            subtitles.append(sub)
            lastEndTime = endTime
        }
        currentText = ""
        inCaption = false
        startTime = nil
    }
}

// MARK: - SCC Exporter

/// Scenarist Closed Captions (CEA-608) format exporter.
/// Produces SCC V1.0 format with timestamped hex word pairs.
public struct SCCExporter: FormatExporter {
    public static let formatID = FormatID.scc
    public static let formatName = String(localized: "SCC (CEA-608 Closed Captions)")
    public static let fileExtension = "scc"

    public static func export(_ tracks: [Track], options: ExportOptions? = nil) throws -> Data {
        guard let track = tracks.first else {
            throw FormatError.invalidData("No tracks to export")
        }
        guard !track.subtitles.isEmpty else {
            throw FormatError.invalidData("No subtitles to export")
        }

        let _ = options?.sourceFrameRate ?? track.subtitles.first?.startTime.frameRate ?? .fps29_97_ndf

        var output = "Scenarist_SCC V1.0\n\n"

        // Word generation is shared with the QuickTime c608 track author —
        // see CEA608Encoder. This serializer only formats hex + timecodes.
        for event in CEA608Encoder.events(for: track) {
            let hexWords = event.pairs.map { String(format: "%02X%02X", $0.0, $0.1) }
            let clearWords = event.clearPairs.map { String(format: "%02X%02X", $0.0, $0.1) }
            output += "\(formatSCCTimecode(event.start))\t\(hexWords.joined(separator: " "))\n"
            output += "\(formatSCCTimecode(event.end))\t\(clearWords.joined(separator: " "))\n\n"
        }

        guard let data = output.data(using: .utf8) else {
            throw FormatError.fileWriteFailed("Cannot encode SCC as UTF-8")
        }
        return data
    }

    // MARK: - SCC Export Helpers

    private static func formatSCCTimecode(_ tc: Timecode) -> String {
        let (h, m, s, f) = tc.components
        return String(format: "%02d:%02d:%02d:%02d", h, m, s, f)
    }
}