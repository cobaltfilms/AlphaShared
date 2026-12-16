import Foundation
import AlphaSubCore
import AlphaSubDCPNaming

// MARK: - Loose MXF probe
//
// Wraps the bundled `asdcp-info` CLI to classify a standalone MXF track file
// (not part of an imported DCP folder) into a DCPAssetRef: essence kind
// (picture/sound/subtitle), edit rate, duration, AssetUUID, encryption state,
// and language. Used by the reel/asset editor to assemble or repair a
// composition from loose MXFs.

public enum MXFProbe {

    public struct Result {
        /// Essence kind inferred from the asdcp-info "essence type" string.
        public var kind: DCPAssetKind
        /// SMPTE or InterOp, from the label-set type.
        public var standard: DCPStandard
        public var editRateNum: Int
        public var editRateDen: Int
        public var durationEditUnits: Int
        public var assetUUID: UUID?
        public var isEncrypted: Bool
        public var keyID: UUID?
        public var language: String?
        public var isStereoscopic: Bool
        /// Raw essence-type string ("JPEG 2000 pictures", "PCM audio",
        /// "Timed Text"…) — shown in the UI for transparency.
        public var essenceTypeLabel: String
        /// Full asdcp-info stdout, kept for the debug popover.
        public var rawOutput: String
        /// Colour signalling from the picture essence descriptor. Empty for
        /// sound and subtitle assets, and for any descriptor that omits it.
        public var color: DCPColorMetadata = DCPColorMetadata()

        // MARK: Picture geometry
        //
        // `<FrameRate>` and `<ScreenAspectRatio>` are REQUIRED children of a
        // CPL's `MainPicture` (ST 429-7 PictureTrackFileAssetType). They are
        // not derivable from anything else the probe already read, and a
        // picture placed from a loose MXF used to reach the writer without
        // them — which produced a schema-invalid CPL that easyDCP and
        // ClairMeta both reject. The descriptor states both; read them.

        /// `<ScreenAspectRatio>` form ("2048 858") of the descriptor's
        /// AspectRatio. Nil for sound and subtitle essence.
        public var aspectRaw: String?
        /// `<FrameRate>` form ("24 1") — the picture's own rate, which is the
        /// descriptor's SampleRate. NOT the edit rate: a stereoscopic track
        /// file carries 48 1 here against an edit rate of 24 1.
        public var frameRateRaw: String?
        /// StoredWidth/StoredHeight, for the 429-16 MainPictureStoredArea.
        public var storedWidth: Int?
        public var storedHeight: Int?

        /// Builds a DCPAssetRef ready to drop into a DCPReel slot. `filePath`
        /// is the absolute path of the probed file; `packagePath` is nil
        /// (loose MXFs have no package-relative path until they're placed).
        public func assetRef(filePath: String) -> DCPAssetRef {
            var ref = DCPAssetRef(
                uuid: assetUUID ?? UUID(),
                kind: kind,
                editRateNum: editRateNum, editRateDen: editRateDen,
                intrinsicDuration: durationEditUnits,
                entryPoint: 0, duration: durationEditUnits,
                language: language)
            ref.filePath = filePath
            ref.keyID = keyID
            ref.aspectRaw = aspectRaw
            ref.frameRateRaw = frameRateRaw
            if !color.isEmpty { ref.color = color }
            return ref
        }
    }

    public enum ProbeError: LocalizedError {
        case toolMissing
        case notMXF
        case failed(String)
        /// The probe was killed by the watchdog. Whatever it had already
        /// written is a fragment, not an answer — see `probe(url:)`.
        case timedOut
        /// The output identified the essence but stated no edit rate. The
        /// rate drives durations, reel fitting and the CPL's own EditRate, so
        /// there is nothing safe to do with the file without it.
        case noEditRate

        public var errorDescription: String? {
            switch self {
            case .toolMissing:
                return String(localized: "The bundled asdcp-info tool is missing — cannot classify the MXF.")
            case .notMXF:
                return String(localized: "This file is not a recognized AS-DCP MXF essence container.")
            case .failed(let m):
                return String(localized: "asdcp-info failed: \(m)")
            case .timedOut:
                return String(localized: "Reading this MXF's header took too long and was stopped. It was not imported, because a partly-read header cannot be trusted to state the right frame rate.")
            case .noEditRate:
                return String(localized: "This MXF states no edit rate that could be read, so its frame rate is unknown.")
            }
        }
    }

    /// Test hook: explicit asdcp-info path.
    public static var asdcpInfoOverride: String?

    static var resolvedAsdcpInfo: String? {
        if let asdcpInfoOverride { return asdcpInfoOverride }
        if let dir = DCPValidator.bundledAsdcpDirectory() {
            return dir + "/asdcp-info"
        }
        for candidate in ["/opt/homebrew/bin/asdcp-info", "/usr/local/bin/asdcp-info"]
        where ExecutableArchitecture.canExecute(atPath: candidate) {
            return candidate
        }
        return nil
    }

    /// Probes a single MXF file. Synchronous — runs asdcp-info (typically
    /// <1 s for a feature-length track: it reads only the header partition).
    public static func probe(url: URL) throws -> Result {
        guard let info = resolvedAsdcpInfo else { throw ProbeError.toolMissing }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: info)
        // -i: identity (AssetUUID, encryption). -H: header metadata
        // (EditRate). -d: essence descriptor (language, duration).
        proc.arguments = ["-i", "-H", "-d", url.path]
        // stdout and stderr apart. asdcp-info warns on stderr about any UL
        // its dictionary lacks — DaVinci Resolve 21.2.1 writes one
        // (060e2b34.0101010e.04040503) in every track file — and stderr is
        // unbuffered while stdout to a pipe is not, so the warning arrived
        // first through a shared pipe and the parser, reading the first line,
        // refused the file as "not an AS-DCP MXF". A warning can also land in
        // the middle of a stdout line, so the two are never mixed.
        let pipe = Pipe()
        let errorPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errorPipe
        try proc.run()
        // stderr is drained beside stdout, so a chatty stderr can never fill
        // its pipe and stop the process.
        var errorData = Data()
        let errorDrained = DispatchGroup()
        errorDrained.enter()
        DispatchQueue.global().async {
            errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            errorDrained.leave()
        }
        // asdcp-info is fast but bound it so a hung process can't wedge the UI.
        //
        // A killed run must NOT be parsed. asdcp-info prints the essence-type
        // line first and the descriptor block last, so a fragment still
        // satisfies the parser's opening pattern while carrying no rate — and
        // the rate fallback then reported a confident 24/1 for a 25 fps file.
        // A slow disk is a reason to say so, never to guess a frame rate.
        let timeout = DispatchWorkItem { proc.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        // Read to the end first, then wait: the read ends when asdcp-info
        // exits or the watchdog kills it. Waiting first only worked while the
        // whole dump fitted in the pipe. An ordinary track's is 13–17 KB; a
        // pipe holds 16 to 64 KB, and 512 bytes on a Mac whose kernel pipe
        // memory has run out — on that Mac (2026-12-02) asdcp-info
        // stopped on the full pipe, every MXF held the main thread for the
        // watchdog's 15 s and was then refused as too slow.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        timeout.cancel()
        errorDrained.wait()
        let standardOutput = String(data: data, encoding: .utf8) ?? ""
        // A file asdcp-info cannot open at all says why on stderr alone
        // ("Unexpected UL preamble"); that is what is parsed — and refused —
        // when stdout is empty.
        let output = standardOutput.isEmpty
            ? (String(data: errorData, encoding: .utf8) ?? "")
            : standardOutput
        // The watchdog's terminate() lands as SIGTERM, so an uncaught signal
        // means either it fired or asdcp-info crashed. Neither leaves output
        // worth parsing.
        if proc.terminationReason == .uncaughtSignal { throw ProbeError.timedOut }
        guard proc.terminationStatus == 0 || !output.isEmpty else {
            throw ProbeError.failed(output.isEmpty
                ? "exit \(proc.terminationStatus)" : output)
        }
        return try parse(output, fileURL: url)
    }

    // MARK: - Parsing

    static func parse(_ output: String, fileURL: URL) throws -> Result {
        // First line: "SMPTE 429 file essence type is Timed Text, (29773 edit units)."
        // or for non-MXF: "File is not AS-DCP: ..."
        //
        // The sentence is looked for, not taken from the first line: a
        // warning printed ahead of it ("UL Dictionary: unknown UL: …") is
        // not a verdict on the file.
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        let verdict = lines.first(where: {
            $0.contains("file essence type is") || $0.contains("File is not AS-DCP")
                || $0.contains("not proper OP-Atom")
        }) ?? lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        guard let verdict else { throw ProbeError.notMXF }
        let firstLine = String(verdict)

        if firstLine.contains("File is not AS-DCP") || firstLine.contains("not proper OP-Atom") {
            throw ProbeError.notMXF
        }

        // Extract essence type label and edit-unit count.
        // Pattern: "<label> file essence type is <type>, (<n> edit unit<s>)."
        let essencePattern = #"file essence type is (.+?), \((\d+) edit unit"# as NSString
        let regex = try NSRegularExpression(pattern: essencePattern as String, options: [])
        let match = regex.firstMatch(in: firstLine, options: [], range: NSRange(location: 0, length: firstLine.utf16.count))
        guard let match else { throw ProbeError.notMXF }
        let label = (firstLine as NSString).substring(with: match.range(at: 1))
        let durationStr = (firstLine as NSString).substring(with: match.range(at: 2))
        let duration = Int(durationStr) ?? 0

        let kind = classifyEssenceType(label)
        let standard: DCPStandard = firstLine.lowercased().contains("smpte") ? .smpte : .interop
        let isStereo = label.lowercased().contains("stereoscopic")

        // Parse the -i identity block and -H -d descriptor fields.
        // asdcp-info emits "  FieldName: value" (colon) in the -i summary
        // and "  FieldName = value" (equals) in the -H header dump.
        let assetUUID = parseUUIDField(output, keys: ["AssetUUID"])
        let isEncrypted = parseBoolField(output, key: "EncryptedEssence")
        let keyID = parseUUIDField(output, keys: ["CryptographicKeyID"])
        let language = parseStringField(output, keys: ["RFC5646LanguageTagList"])
        guard let (rateNum, rateDen) = parseRateField(output) else {
            throw ProbeError.noEditRate
        }

        return Result(
            kind: kind,
            standard: standard,
            editRateNum: rateNum, editRateDen: rateDen,
            durationEditUnits: duration,
            assetUUID: assetUUID,
            isEncrypted: isEncrypted,
            keyID: keyID,
            language: language,
            isStereoscopic: isStereo,
            essenceTypeLabel: label,
            rawOutput: output,
            color: kind == .picture ? parseColorMetadata(output) : DCPColorMetadata(),
            aspectRaw: kind == .picture ? parseRatioField(output, key: "AspectRatio") : nil,
            frameRateRaw: kind == .picture ? parseRatioField(output, key: "SampleRate") : nil,
            storedWidth: kind == .picture ? parseIntField(output, key: "StoredWidth") : nil,
            storedHeight: kind == .picture ? parseIntField(output, key: "StoredHeight") : nil)
    }

    /// A rational descriptor field in the CPL's own notation: asdcp-info
    /// prints "2048/858", ST 429-7 writes "2048 858". A bare integer is
    /// completed with a denominator of 1 ("24" → "24 1"), because the CPL
    /// element is a rational whichever way the tool printed it.
    static func parseRatioField(_ output: String, key: String) -> String? {
        guard let raw = parseStringField(output, keys: [key]) else { return nil }
        guard let rate = parseRate(raw) else { return nil }
        return "\(rate.0) \(rate.1)"
    }

    // MARK: Colour signalling
    //
    // asdcp-info prints the picture descriptor's colour fields as raw SMPTE
    // ULs. The registry (RP 224) assigns each a short name; the last two
    // meaningful bytes identify the value within its family, and the version
    // byte (the eighth) varies between writers for the same value — DCP-o-matic
    // and easyDCP disagree on it — so the lookup deliberately ignores it.

    /// UL suffix (bytes 9-16, hex, no dots) -> registry short name.
    ///
    /// The first three entries used to be rotated: 03.01 was read as PAL,
    /// 03.02 as Rec. 709 and 03.03 as SMPTE 170M, so every Rec. 709 source
    /// probed came back claiming 170M primaries and vice versa. Nothing
    /// noticed because a DCP is always DCDM (03.05, which was right); it
    /// surfaced the moment we started AUTHORING display-referred track files
    /// and reading our own labels back. Both asdcplib's MDD table (CineCert)
    /// and FFmpeg's `ff_mxf_color_primaries_uls` agree on the order below.
    private static let colorPrimariesNames: [String: String] = [
        "0401010103010000": "SMPTE_170M",
        "0401010103020000": "ITU_R_470_PAL",
        "0401010103030000": "ITU_R_709_2",
        "0401010103040000": "ITU_R_2020",
        "0401010103050000": "SMPTE_428_1",
        "0401010103060000": "P3_D65",
        "0401010103070000": "ACES",
        "0401010103080000": "CINEMA_MEZZANINE",
        "04010101030a0000": "P3_DCI",
    ]

    private static let transferCharacteristicNames: [String: String] = [
        "0401010101010000": "ITU_R_470_PAL",
        "0401010101020000": "ITU_R_709_2",
        "0401010101030000": "SMPTE_240M",
        "0401010101040000": "SMPTE_274M_296M",
        "0401010101050000": "ITU_R_1361",
        "0401010101060000": "LINEAR",
        "0401010101070000": "SMPTE_428_1",
        "0401010101080000": "IEC_61966_2_4_xvYCC",
        "0401010101090000": "ITU_R_2020",
        "04010101010a0000": "SMPTE_ST_2084_PQ",
        "04010101010b0000": "ITU_R_2100_HLG",
        "04010101010c0000": "GAMMA_2_6",
        "04010101010d0000": "sRGB",
    ]

    /// 02.03 used to be labelled ITU_R_2020_NCL. It is SMPTE 240M; Rec. 2020
    /// non-constant luminance is 02.06, which was missing entirely.
    private static let codingEquationsNames: [String: String] = [
        "0401010102010000": "ITU_R_601_4",
        "0401010102020000": "ITU_R_709_2",
        "0401010102030000": "SMPTE_240M",
        "0401010102040000": "YCgCo",
        "0401010102050000": "GBR",
        "0401010102060000": "ITU_R_2020_NCL",
    ]

    static func parseColorMetadata(_ output: String) -> DCPColorMetadata {
        var color = DCPColorMetadata()
        color.primaries = namedUL(output, key: "ColorPrimaries", in: colorPrimariesNames)
        color.transferCharacteristic = namedUL(output, key: "TransferCharacteristic",
                                               in: transferCharacteristicNames)
        color.codingEquations = namedUL(output, key: "CodingEquations", in: codingEquationsNames)
        color.componentMinRef = parseIntField(output, key: "ComponentMinRef")
        color.componentMaxRef = parseIntField(output, key: "ComponentMaxRef")
        return color
    }

    /// Reads a UL-valued descriptor field and maps it to its registry name,
    /// falling back to the raw UL so an unrecognised value is preserved rather
    /// than dropped.
    private static func namedUL(_ output: String, key: String,
                                in table: [String: String]) -> String? {
        guard let raw = parseStringField(output, keys: [key]) else { return nil }
        // "060e2b34.0401010d.04010101.03050000" -> "0401010103050000".
        let groups = raw.split(separator: ".")
        guard groups.count == 4 else { return raw }
        let suffix = (groups[2] + groups[3]).lowercased()
        return table[suffix] ?? raw
    }

    private static func parseIntField(_ output: String, key: String) -> Int? {
        parseStringField(output, keys: [key]).flatMap(Int.init)
    }

    /// Maps the asdcp-info essence-type label to a DCPAssetKind.
    /// "JPEG 2000 pictures" / "JPEG 2000 stereoscopic pictures" → picture,
    /// "PCM audio" → sound, "Timed Text" → subtitle.
    static func classifyEssenceType(_ label: String) -> DCPAssetKind {
        let lower = label.lowercased()
        if lower.contains("timed text") { return .subtitle }
        // Immersive audio (Dolby Atmos, ST 429-18 auxiliary data) is sound, and
        // asdcp-info names it "Dolby ATMOS" — neither "pcm" nor "audio". It
        // therefore fell through to the picture branch, so importing an Atmos
        // track file put it in the Bin as PICTURE, offered it for a reel's
        // picture slot, and would have written a package with an Atmos file
        // where the JPEG 2000 belongs.
        if lower.contains("pcm") || lower.contains("audio") || lower.contains("atmos") {
            return .sound
        }
        // JPEG 2000, MPEG2 video, JPEG XS → picture (any video essence).
        return .picture
    }

    /// How many channels a sound MXF's descriptor declares, from the same
    /// probe output the caller already has. Nil for essence with no channel
    /// count (picture, timed text, Atmos).
    public static func channelCount(_ output: String) -> Int? {
        descriptorInt(output, field: "ChannelCount")
    }

    /// The audio sampling rate in Hz ("AudioSamplingRate: 48000/1").
    public static func samplingRate(_ output: String) -> Int? {
        descriptorInt(output, field: "AudioSamplingRate")
    }

    /// The ST 429-2 channel assignment a sound MXF declares, as the
    /// configuration number asdcp-info prints (`ChannelFormat: 5`).
    ///
    /// Nil means the file declares none — "Not Labeled", which is not a value
    /// a DCP sound track file may carry. Distinguishing "declares 0" from
    /// "field absent" matters: both print as the same thing to a reader that
    /// defaults, and one of them is a package that will be rejected.
    public static func channelAssignment(_ output: String) -> Int? {
        guard let number = descriptorInt(output, field: "ChannelFormat") else { return nil }
        return number == 0 ? nil : number
    }

    /// One integer field of the descriptor dump. asdcp-info writes
    /// "  Field: value" in its summary and "  Field = value" in the header
    /// dump, so both separators are accepted.
    private static func descriptorInt(_ output: String, field: String) -> Int? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(field) else { continue }
            let rest = trimmed.dropFirst(field.count)
                .drop { $0 == " " || $0 == ":" || $0 == "=" }
            if let value = Int(rest.prefix { $0.isNumber }) { return value }
        }
        return nil
    }

    /// True when the label names immersive audio rather than PCM.
    ///
    /// An Atmos track file is sound, but it is NOT the main sound track file:
    /// it rides alongside the PCM bed as its own auxiliary asset, carries no
    /// channel count, and cannot be routed, monitored or rewrapped as PCM.
    /// Anything that would treat it as PCM has to ask first.
    public static func isImmersiveAudio(_ label: String) -> Bool {
        let lower = label.lowercased()
        return lower.contains("atmos") || lower.contains("immersive")
    }

    // MARK: Field parsers
    //
    // asdcp-info emits two line shapes depending on the flag:
    //   -i summary:  "  FieldName: value"
    //   -H/-d dump:  "  FieldName = value"
    // `fieldValue` accepts both separators.

    /// `separator` pins which of asdcp-info's two notations the line must use:
    /// ":" is the `-i`/`-d` summary, "=" the `-H` header dump. Passing nil
    /// accepts either, which is what every caller but the rate parser wants —
    /// only the rate needs to tell the descriptor's figure from a track's.
    private static func fieldValue(_ line: String, key: String, separator: Character? = nil) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count > key.count else { return nil }
        let prefix = trimmed.prefix(key.count)
        guard prefix.lowercased() == key.lowercased() else { return nil }
        let rest = trimmed.dropFirst(key.count)
        if let separator {
            guard rest.drop(while: { $0.isWhitespace }).first == separator else { return nil }
        }
        // Strip ":" or "=" plus surrounding whitespace.
        let cleaned = rest.drop(while: { $0 == ":" || $0 == "=" || $0.isWhitespace })
        let value = String(cleaned).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    private static func parseUUIDField(_ output: String, keys: [String]) -> UUID? {
        for line in output.split(separator: "\n") {
            for key in keys {
                if let value = fieldValue(String(line), key: key),
                   let uuid = UUID(uuidString: value) { return uuid }
            }
        }
        return nil
    }

    private static func parseBoolField(_ output: String, key: String) -> Bool {
        for line in output.split(separator: "\n") {
            if let value = fieldValue(String(line), key: key) {
                return value.lowercased() == "yes"
            }
        }
        return false
    }

    private static func parseStringField(_ output: String, keys: [String]) -> String? {
        for line in output.split(separator: "\n") {
            for key in keys {
                if let value = fieldValue(String(line), key: key) { return value }
            }
        }
        return nil
    }

    /// Parses the edit rate, or nil when the output states none.
    ///
    /// asdcp-info prints the rate three times, and they are not the same
    /// number. In priority order:
    ///
    /// 1. `EditRate: n/d` — the `-d` essence-descriptor summary, printed once
    ///    per file with a colon. This is the file's edit rate, full stop.
    /// 2. `EditRate = n/d` — the `-H` header dump, printed per track. The
    ///    timecode track's comes first and is normally the same; it is a
    ///    fallback because it is a track's rate, not the descriptor's.
    /// 3. `SampleRate = n/d` — the FileDescriptor's. Last, and this is the
    ///    correction: it used to come FIRST, on the reasoning that the
    ///    descriptor outranks a track. But SampleRate is not an edit rate. A
    ///    stereoscopic picture track file carries SampleRate 48/1 against an
    ///    edit rate of 24/1 (one sample per eye), so preferring it doubled a
    ///    3D asset's rate — and the doubled figure was then written into the
    ///    CPL's own `<EditRate>`. `frameRateRaw` still reads SampleRate,
    ///    which is exactly what the CPL's `<FrameRate>` wants.
    ///
    /// Returning nil rather than a 24/1 default is the other half of the fix:
    /// a rate that could not be read is not 24 fps, and reporting it as 24 fps
    /// is indistinguishable from a file that really is 24 fps.
    static func parseRateField(_ output: String) -> (Int, Int)? {
        let lines = output.split(separator: "\n").map(String.init)
        let order: [(String, Character)] = [("EditRate", ":"), ("EditRate", "="), ("SampleRate", "=")]
        for (key, separator) in order {
            for line in lines {
                if let value = fieldValue(line, key: key, separator: separator),
                   let rate = parseRate(value) { return rate }
            }
        }
        return nil
    }

    private static func parseRate(_ s: String) -> (Int, Int)? {
        let parts = s.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if parts.count == 2, parts[1] > 0 { return (parts[0], parts[1]) }
        if parts.count == 1 { return (parts[0], 1) }
        return nil
    }
}