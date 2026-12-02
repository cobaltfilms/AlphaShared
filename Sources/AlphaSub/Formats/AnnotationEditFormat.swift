import Foundation
import CoreText
import AlphaSubCore
import ObjCExceptionCatcher

// MARK: - Annotation Edit project (.mvtt) importer

/// Reads a zeitAnker Annotation Edit project.
///
/// A `.mvtt` is an `NSKeyedArchiver` binary property list. The root object
/// carries the document settings (`timecodeInfo`, `docInfo`, …) and `tracks`,
/// an array of `TrackEntry`; each track holds `textBoxEntries`, an array of
/// `TextBoxEntry` — one per subtitle.
///
/// What this reader relies on, all checked against real projects:
///
/// - `start` / `end` are in **1/600 s** — QuickTime's movie timescale, so a
///   25 fps frame is 24 units. They are archived as `NSDecimalNumber` by
///   recent versions and as a plain `NSNumber` (integer or double) by older
///   ones; both read as `NSNumber`. The values are absolute: a programme that
///   starts at 01:00:00:00 has cues at 2 160 000 and beyond.
/// - `timecodeInfo.timecodeString` names the rate the user chose ("25 fps",
///   "29.97 fps DF", …). Templates from older versions have no
///   `timecodeInfo`; their tracks come back without a frame rate so the app
///   asks for one, exactly as it does for an SRT.
/// - `textEntry` is the cue text, lines separated by "\n". `styleItalic`
///   makes the whole cue italic.
/// - `verticalAlignment == 1` is a cue placed at the top (on-screen text
///   translations in the samples). Other values have not been observed and
///   are left at the track default.
///
/// The decoder never instantiates a class it was not told about: secure
/// coding is on, the two Annotation Edit classes are mapped onto local
/// stand-ins that read only the keys listed here, and every other custom
/// class in the archive (karaoke entries, QuickTime track entries, …) is
/// replaced by an inert placeholder.
public struct AnnotationEditImporter: FormatImporter {
    public static let formatID = FormatID.annotationEdit
    public static let formatName = String(localized: "Annotation Edit Project")
    public static let fileExtensions = ["mvtt"]

    /// QuickTime's movie timescale, the unit of every Annotation Edit time.
    static let unitsPerSecond = 600.0

    public static func canImport(_ data: Data) -> Bool {
        guard data.starts(with: Array("bplist00".utf8)) else { return false }
        return data.range(of: Data("TextBoxEntry".utf8)) != nil
            && data.range(of: Data("textBoxEntries".utf8)) != nil
    }

    /// Decodes inside an Objective-C exception handler. Secure coding with
    /// `.setErrorAndReturn` still RAISES on some malformed archives — an
    /// array that contains itself, an attributed string whose runs point past
    /// its attribute table — and an uncaught NSException ends the app
    /// (security review 2026-12-02, L-1). It becomes an import error instead.
    public static func `import`(_ data: Data, options: ImportOptions? = nil) throws -> [Track] {
        var outcome: Result<[Track], Error> =
            .failure(FormatError.invalidData(String(localized: "This is not an Annotation Edit project.")))
        if let reason = ObjCExceptionCatcher.catchException({
            outcome = Result { try decode(data, options: options) }
        }) {
            throw FormatError.invalidData(String(localized: "The Annotation Edit project could not be read: \(reason)"))
        }
        return try outcome.get()
    }

    /// The most cues one project may hold, all tracks together. The
    /// unarchiver hands back a shared object as often as it is referenced,
    /// and each reference became a cue of its own (L-1).
    static let maxCues = 100_000

    private static func decode(_ data: Data, options: ImportOptions?) throws -> [Track] {
        // Shape first: nothing the unarchiver would recurse or loop on
        // without limit gets that far (KeyedArchiveShape).
        let archive: Data
        do {
            archive = try KeyedArchiveShape.checked(data)
        } catch KeyedArchiveShape.ShapeError.refused(let why) {
            throw FormatError.invalidData(String(localized: "This Annotation Edit project cannot be read safely (\(why))."))
        } catch {
            throw FormatError.invalidData(String(localized: "This is not an Annotation Edit project."))
        }
        let unarchiver: NSKeyedUnarchiver
        do {
            unarchiver = try NSKeyedUnarchiver(forReadingFrom: archive)
        } catch {
            throw FormatError.invalidData(String(localized: "This is not an Annotation Edit project."))
        }
        unarchiver.requiresSecureCoding = true
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        unarchiver.setClass(AETrackEntry.self, forClassName: "TrackEntry")
        unarchiver.setClass(AETextBoxEntry.self, forClassName: "TextBoxEntry")
        let placeholder = AEPlaceholderDelegate()
        unarchiver.delegate = placeholder
        defer { unarchiver.finishDecoding() }

        // Not decodeArrayOfObjects: its nesting limit carries down into the
        // objects it decodes and rejects an attributed `textEntry`'s own
        // attribute table.
        let tracks = (unarchiver.decodeObject(of: [NSArray.self, AETrackEntry.self], forKey: "tracks") as? [Any])?
            .compactMap { $0 as? AETrackEntry }
        if let error = unarchiver.error {
            throw FormatError.invalidData(String(localized: "The Annotation Edit project could not be read: \(error.localizedDescription)"))
        }
        guard let tracks else {
            throw FormatError.invalidData(String(localized: "This is not an Annotation Edit project."))
        }
        guard tracks.reduce(0, { $0 + $1.entries.count }) <= maxCues else {
            throw FormatError.invalidData(String(localized: "This Annotation Edit project holds more than \(maxCues) cues."))
        }

        let timecodeInfo = unarchiver.decodeObject(
            of: [NSDictionary.self, NSString.self, NSNumber.self], forKey: "timecodeInfo") as? NSDictionary
        let declaredRate = timecodeInfo.flatMap(frameRate(fromTimecodeInfo:))
        let parseRate = declaredRate ?? options?.targetFrameRate ?? .fps25

        var result: [Track] = []
        for entry in tracks {
            var metadata: FormatMetadata = [:]
            if let v = entry.identifier, !v.isEmpty { metadata["ae_identifier"] = v }
            if let v = entry.author, !v.isEmpty { metadata["ae_author"] = v }
            if let v = entry.shortInfo, !v.isEmpty { metadata["ae_short_info"] = v }
            // Not applied: every project seen so far has 0, and the unit and
            // direction of a non-zero offset are unverified. Kept so a
            // non-zero value is at least visible.
            if let v = entry.trackOffset, v != 0 { metadata["ae_track_offset"] = String(v) }

            let subtitles = entry.entries
                .sorted { $0.start < $1.start }
                .map { subtitle(from: $0, frameRate: parseRate) }

            var language = options?.defaultLanguage ?? ""
            if let name = entry.translatedLanguage, let code = languageCode(forName: name) {
                language = code
            }

            result.append(Track(
                name: entry.title ?? "",
                language: language,
                subtitles: subtitles,
                formatOrigin: formatID.rawValue,
                metadata: metadata,
                frameRate: declaredRate))
        }

        // A project often carries an untouched "New Track"; bringing it in
        // only adds an empty row. Keep empties only if that is all there is.
        let nonEmpty = result.filter { !$0.subtitles.isEmpty }
        return nonEmpty.isEmpty ? result : nonEmpty
    }

    // MARK: - Mapping

    static func subtitle(from entry: AETextBoxEntry, frameRate: FrameRate) -> Subtitle {
        let start = Timecode.fromSeconds(entry.start / unitsPerSecond, frameRate: frameRate, rounding: .nearest)
        var end = Timecode.fromSeconds(entry.end / unitsPerSecond, frameRate: frameRate, rounding: .nearest)
        if end < start { end = start }

        var sub = Subtitle(startTime: start, endTime: end,
                           textBlocks: textBlocks(from: entry.text, italic: entry.italic))
        sub.isForced = entry.forced
        sub.speaker = entry.person ?? ""
        if entry.verticalAlignment == 1 {
            sub.verticalPosition = .safeArea(.top)
            sub.useCustomPosition = true
        }
        return sub
    }

    /// One block per display line, splitting styled runs at line breaks.
    static func textBlocks(from text: NSAttributedString, italic wholeCueItalic: Bool) -> [TextBlock] {
        var lines: [[TextSegment]] = [[]]
        let full = text.string as NSString
        text.enumerateAttributes(in: NSRange(location: 0, length: full.length)) { attrs, range, _ in
            var style: TextStyle = wholeCueItalic ? [.italic] : []
            if isItalic(attrs) { style.insert(.italic) }
            let run = full.substring(with: range)
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2028}", with: "\n")
            for (i, piece) in run.components(separatedBy: "\n").enumerated() {
                if i > 0 { lines.append([]) }
                if !piece.isEmpty { lines[lines.count - 1].append(TextSegment(text: piece, style: style)) }
            }
        }
        // Trailing spaces are invisible on screen but count against CPL.
        var blocks: [TextBlock] = lines.map { segments in
            var segs = segments
            while let last = segs.last {
                let trimmed = String(last.text.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
                if trimmed.isEmpty { segs.removeLast(); continue }
                segs[segs.count - 1].text = trimmed
                break
            }
            return TextBlock(segments: segs)
        }
        while blocks.last?.segments.isEmpty == true { blocks.removeLast() }
        while blocks.first?.segments.isEmpty == true { blocks.removeFirst() }
        return blocks
    }

    /// An attributed run is italic when its font says so, or when it carries
    /// an obliqueness (Annotation Edit's "faux italics").
    static func isItalic(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
        if let obliqueness = attrs[NSAttributedString.Key("NSObliqueness")] as? NSNumber,
           obliqueness.doubleValue != 0 { return true }
        if let value = attrs[NSAttributedString.Key("NSFont")] {
            let font = value as AnyObject as CFTypeRef
            guard CFGetTypeID(font) == CTFontGetTypeID() else { return false }
            // NSFont is toll-free bridged to CTFont.
            let traits = CTFontGetSymbolicTraits(font as! CTFont)
            return traits.contains(.traitItalic)
        }
        return false
    }

    /// Map Annotation Edit's rate label to a `FrameRate`. The label is what
    /// the user picked, so it wins over the numeric fields; those are the
    /// fallback for a label this reader does not recognise.
    static func frameRate(fromTimecodeInfo info: NSDictionary) -> FrameRate? {
        let label = (info["timecodeString"] as? String)?
            .trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let fps = (info["frameRate"] as? NSNumber)?.doubleValue
            ?? Double(label.split(separator: " ").first.map(String.init) ?? "")
        guard let fps, fps > 0 else { return nil }

        let dropFrame: Bool
        if label.hasSuffix("ndf") {
            dropFrame = false
        } else if label.hasSuffix("df") {
            dropFrame = true
        } else {
            dropFrame = (info["isNDF"] as? NSNumber).map { !$0.boolValue } ?? false
        }

        func near(_ v: Double) -> Bool { abs(fps - v) < 0.01 }
        switch true {
        case near(23.976): return .fps23_976
        case near(24):     return .fps24
        case near(25):     return .fps25
        case near(29.97):  return dropFrame ? .fps29_97_df : .fps29_97_ndf
        case near(30):     return .fps30
        case near(47.952): return .fps47_952
        case near(48):     return .fps48
        case near(50):     return .fps50
        case near(59.94):  return dropFrame ? .fps59_94_df : .fps59_94_ndf
        case near(60):     return .fps60
        default:           return nil
        }
    }

    /// Annotation Edit stores a track's language as an English name
    /// ("French"), or occasionally a code.
    static func languageCode(forName name: String) -> LanguageCode? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let english = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes where code.identifier.count == 2 {
            if code.identifier.caseInsensitiveCompare(trimmed) == .orderedSame
                || english.localizedString(forLanguageCode: code.identifier)?
                    .caseInsensitiveCompare(trimmed) == .orderedSame {
                return LanguageCode(code.identifier)
            }
        }
        return nil
    }
}

// MARK: - Archive stand-ins

/// Every plain value class a key may hold. A key is decoded against all of
/// them and then cast, so a value of an unexpected type reads as absent
/// instead of failing the whole archive (secure decoding would otherwise
/// record an error and stop).
///
/// The AppKit text classes are what an attributed `textEntry` carries in its
/// attributes (partial italics are an italic `NSFont` run). They are looked up
/// by name so this target does not link AppKit; the app always has it loaded.
private let plainValueClasses: [AnyClass] = [
    NSString.self, NSNumber.self, NSDecimalNumber.self, NSAttributedString.self,
    NSDate.self, NSData.self, NSArray.self, NSDictionary.self, AEPlaceholder.self,
] + appKitTextClasses

/// What an attributed `textEntry` carries in its attributes (partial italics
/// are an italic `NSFont` run). Looked up by name so this target does not link
/// AppKit; the app always has it loaded. Kept apart from the collection
/// classes: offering NSArray as well makes NSAttributedString's own decoding
/// of its attribute table fail its nesting check.
private let appKitTextClasses: [AnyClass] =
    ["NSFont", "NSColor", "NSColorSpace", "NSParagraphStyle", "NSMutableParagraphStyle",
     "NSTextTab", "NSShadow"].compactMap(NSClassFromString)

private func decodeValue(_ coder: NSCoder, _ key: String) -> Any? {
    coder.decodeObject(of: plainValueClasses, forKey: key)
}

private func decodeString(_ coder: NSCoder, _ key: String) -> String? {
    decodeValue(coder, key) as? String
}

private func decodeNumber(_ coder: NSCoder, _ key: String) -> NSNumber? {
    decodeValue(coder, key) as? NSNumber
}

/// `TrackEntry` — one Annotation Edit track.
@objc(AlphaSubAnnotationEditTrackEntry)
final class AETrackEntry: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }

    let title: String?
    let identifier: String?
    let author: String?
    let shortInfo: String?
    let translatedLanguage: String?
    let trackOffset: Double?
    let entries: [AETextBoxEntry]

    init?(coder: NSCoder) {
        title = decodeString(coder, "title")
        identifier = decodeString(coder, "identifier")
        author = decodeString(coder, "author")
        shortInfo = decodeString(coder, "shortInfo")
        translatedLanguage = decodeString(coder, "translatedLanguage")
        trackOffset = decodeNumber(coder, "trackOffset")?.doubleValue
        entries = (coder.decodeObject(of: [NSArray.self, AETextBoxEntry.self], forKey: "textBoxEntries") as? [Any])?
            .compactMap { $0 as? AETextBoxEntry } ?? []
    }

    func encode(with coder: NSCoder) {}
}

/// `TextBoxEntry` — one subtitle.
@objc(AlphaSubAnnotationEditTextBoxEntry)
final class AETextBoxEntry: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }

    let start: Double
    let end: Double
    let text: NSAttributedString
    let italic: Bool
    let forced: Bool
    let person: String?
    let verticalAlignment: Int?

    init?(coder: NSCoder) {
        start = decodeNumber(coder, "start")?.doubleValue ?? 0
        end = decodeNumber(coder, "end")?.doubleValue ?? 0
        let raw = coder.decodeObject(of: [NSAttributedString.self, NSString.self] + appKitTextClasses,
                                     forKey: "textEntry")
        if let attributed = raw as? NSAttributedString {
            text = attributed
        } else {
            text = NSAttributedString(string: (raw as? String) ?? "")
        }
        italic = decodeNumber(coder, "styleItalic")?.boolValue ?? false
        forced = decodeNumber(coder, "forced")?.boolValue ?? false
        person = decodeString(coder, "person")
        verticalAlignment = decodeNumber(coder, "verticalAlignment")?.intValue
    }

    func encode(with coder: NSCoder) {}
}

/// Stands in for every archived class this reader has no use for.
@objc(AlphaSubAnnotationEditPlaceholder)
final class AEPlaceholder: NSObject, NSSecureCoding {
    static var supportsSecureCoding: Bool { true }
    init?(coder: NSCoder) {}
    func encode(with coder: NSCoder) {}
}

/// Answers every class the reader does not know with `AEPlaceholder`.
///
/// Declared with the Objective-C types rather than the overlay's
/// `String` / `[String]`: those are bridged on the way in, and a class list
/// holding anything but strings — the archive's say-so — aborted the bridge
/// (SIGABRT, not an exception; security review 2026-12-02, L-1).
/// KeyedArchiveShape refuses such a list first; this does not rely on it.
final class AEPlaceholderDelegate: NSObject, NSKeyedUnarchiverDelegate {
    @objc(unarchiver:cannotDecodeObjectOfClassName:originalClasses:)
    func placeholder(for unarchiver: NSKeyedUnarchiver,
                     cannotDecodeObjectOfClassName name: NSObject,
                     originalClasses classNames: NSObject) -> AnyClass? {
        AEPlaceholder.self
    }
}
