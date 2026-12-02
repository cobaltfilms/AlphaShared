import Foundation
import AlphaSubCore

// MARK: - Caption stream → tracks

/// Decodes a sequence of timed cc_data triplets (from an MCC file, an H.264
/// SEI stream or an MXF ANC track) into tracks: one per 608 data channel
/// (CC1…CC4) and per 708 service that carried text.
public enum CEACaptionDecoder {

    public static func tracks(from packets: [(time: Timecode, triplets: [CCTriplet])],
                              frameRate: FrameRate, language: LanguageCode? = nil,
                              origin: String) -> [Track] {
        guard let lastTime = packets.last?.time else { return [] }
        let fields = [CEA608Decoder(), CEA608Decoder()]
        let dtvcc = CEA708Decoder()
        for packet in packets {
            for t in packet.triplets where t.valid {
                switch t.type {
                case 0: fields[0].feed(t.d1, t.d2, at: packet.time)
                case 1: fields[1].feed(t.d1, t.d2, at: packet.time)
                default: dtvcc.feed(t, at: packet.time)
                }
            }
        }
        let end = Timecode(totalFrames: lastTime.totalFrames + 1, frameRate: lastTime.frameRate)
        fields.forEach { $0.finish(at: end) }
        dtvcc.finish(at: end)

        func track(_ name: String, _ cues: [Subtitle]) -> Track {
            Track(name: name, language: language ?? "", subtitles: cues, formatOrigin: origin, frameRate: frameRate)
        }
        var cea608: [Track] = []
        for field in 0..<2 {
            for ch in 0..<2 {
                let cues = fields[field].subtitles(channel: ch)
                if !cues.isEmpty { cea608.append(track("CC\(field * 2 + ch + 1)", cues)) }
            }
        }
        let cea708 = dtvcc.subtitles().map { track("CEA-708 Service \($0.service)", $0.cues) }

        // Most files carry the same captions twice, as 608 for old decoders and 708
        // for new ones. Offer that once.
        let service1 = cea708.first { $0.name.hasSuffix("Service 1") }
        let kept = cea608.filter { t in
            guard t.name == "CC1", let s1 = service1 else { return true }
            return t.subtitles.map(\.plainText) != s1.subtitles.map(\.plainText)
        }
        return cea708 + kept
    }
}

// MARK: - MCC importer

/// MacCaption (.mcc): CEA-608/708 caption data as timed ancillary-data packets.
public struct MCCImporter: FormatImporter {
    public static let formatID = FormatID.mcc
    public static let formatName = String(localized: "MCC (MacCaption CEA-608/708)")
    public static let fileExtensions = ["mcc"]

    public static func canImport(_ data: Data) -> Bool {
        guard let head = String(data: data.prefix(256), encoding: .utf8)
                ?? String(data: data.prefix(256), encoding: .isoLatin1)
        else { return false }
        return head.contains("File Format=MacCaption_MCC")
    }

    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        let opts = options ?? ImportOptions()
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw FormatError.unsupportedEncoding("Cannot decode MCC data")
        }
        guard text.contains("File Format=MacCaption_MCC") else {
            throw FormatError.invalidData("Not an MCC file")
        }

        struct Line { var h, m, s, f: Int; var drop: Bool; var packet: CDPPacket }
        var lines: [Line] = []
        var rateText = ""

        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("//") || line.hasPrefix("File Format=") { continue }
            if line.hasPrefix("Time Code Rate=") { rateText = String(line.dropFirst("Time Code Rate=".count)); continue }
            if line.contains("="), !line.first!.isNumber { continue }

            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let tc = parts[0].split(whereSeparator: { $0 == ":" || $0 == ";" }).compactMap { Int($0) }
            guard tc.count == 4,
                  let bytes = MCCCodec.decode(parts.dropFirst().joined()),
                  let cdp = CDP.cdp(fromANCPayload: bytes),
                  let packet = CDP.parse(cdp)
            else { continue }
            lines.append(Line(h: tc[0], m: tc[1], s: tc[2], f: tc[3], drop: parts[0].contains(";"), packet: packet))
        }
        guard !lines.isEmpty else {
            throw FormatError.invalidData("The MCC file holds no caption data")
        }

        let drop = rateText.uppercased().contains("DF") || lines[0].drop
        var rate = CDP.frameRate(forCode: lines[0].packet.rateCode, dropFrame: drop) ?? .fps29_97_ndf
        if let target = opts.targetFrameRate, target.nominalFPS == rate.nominalFPS { rate = target }

        let timed = lines.map { l in
            (time: Timecode(h: l.h, m: l.m, s: l.s, f: l.f, frameRate: rate), triplets: l.packet.triplets)
        }
        let tracks = CEACaptionDecoder.tracks(from: timed, frameRate: rate, language: opts.defaultLanguage, origin: "mcc")
        guard !tracks.isEmpty else {
            throw FormatError.invalidData("The MCC file holds no caption text")
        }
        return tracks
    }
}

// MARK: - MCC exporter

public struct MCCExporter: FormatExporter {
    public static let formatID = FormatID.mcc
    public static let formatName = String(localized: "MCC (MacCaption CEA-608/708)")
    public static let fileExtension = "mcc"

    public static func export(_ tracks: [Track], options: ExportOptions? = nil) throws -> Data {
        guard let track = tracks.first else { throw FormatError.invalidData("No tracks to export") }
        guard !track.subtitles.isEmpty else { throw FormatError.invalidData("No subtitles to export") }
        let rate = options?.sourceFrameRate ?? track.subtitles.first?.startTime.frameRate ?? .fps29_97_ndf

        let frames: [CEACaptionEncoder.Frame]
        do {
            frames = try CEACaptionEncoder.frames(for: track, rate: rate)
        } catch {
            throw FormatError.invalidData("\(rate.label) cannot carry CEA-608/708 captions")
        }

        var out = "File Format=MacCaption_MCC V1.0\n\n"
        out += "///////////////////////////////////////////////////////////////////////////////////\n"
        out += "// Ancillary Data Packet Transfer File\n"
        out += "// CEA-608 and CEA-708 caption data as SMPTE 334-1 packets (DID 61h, SDID 01h)\n"
        out += "///////////////////////////////////////////////////////////////////////////////////\n\n"

        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "EEEE, MMMM d, yyyy"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "HH:mm:ss"
        let now = Date()
        out += "UUID=\(UUID().uuidString)\n"
        out += "Creation Program=AlphaSUB\n"
        out += "Creation Date=\(date.string(from: now))\n"
        out += "Creation Time=\(time.string(from: now))\n"
        out += "Time Code Rate=\(rateText(rate))\n\n"

        for (index, frame) in frames.enumerated() {
            let tc = Timecode(totalFrames: frame.number, frameRate: rate)
            let cdp = CDP.build(triplets: frame.triplets, rate: rate, sequence: UInt16(truncatingIfNeeded: index), timecode: tc)
            out += "\(tc.smpteString)\t\(MCCCodec.encode(CDP.ancPayload(cdp)))\n"
        }

        guard let data = out.data(using: .utf8) else {
            throw FormatError.fileWriteFailed("Cannot encode MCC as UTF-8")
        }
        return data
    }

    /// MCC V1.0 names rates by their nominal value; the CDP header says which of
    /// 23.976/24 and 29.97/30 it really is.
    static func rateText(_ rate: FrameRate) -> String {
        switch rate {
        case .fps23_976, .fps24: return "24"
        case .fps25: return "25"
        case .fps29_97_df: return "30DF"
        case .fps29_97_ndf, .fps30: return "30"
        case .fps50: return "50"
        case .fps59_94_df: return "60DF"
        case .fps59_94_ndf, .fps60: return "60"
        case .fps47_952, .fps48: return "48"
        }
    }
}
