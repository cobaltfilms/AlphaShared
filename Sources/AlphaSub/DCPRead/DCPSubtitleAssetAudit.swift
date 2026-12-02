import Foundation
import AlphaSubCore

// MARK: - Auditing a finished subtitle track file
//
// A 429-5 MXF carries its own document AND its own fonts, so it can be checked
// on its own terms: pull the 428-7 XML and the font clips out, and ask whether
// the font can draw the text.
//
// Without it, an asset whose subset font cannot draw its text (say, Dutch
// text with an English-only subset) is only caught at the lab, as "One or
// more characters required by the timed text are missing in the Font file",
// after the master was made.
//
// It reads an MXF that already exists: a passthrough asset from a supplier, a
// rewrapped one, or a package being validated. Generated assets are checked
// before writing, against the track and the font about to be embedded.

public enum DCPSubtitleAssetAudit {

    public struct Finding: Sendable, Equatable {
        /// The asset audited.
        public let asset: URL
        /// Characters the embedded font cannot draw.
        public let missing: [String]
        /// How many places in the document need them.
        public let occurrences: Int
        /// The first line of text that needs one.
        public let firstText: String?

        public var message: String {
            let chars = missing.map { "'\($0)'" }.joined(separator: ", ")
            let placesText = "\(occurrences)"
            let example = firstText.map { " First: “\($0)”." } ?? ""
            return String(localized: "\(asset.lastPathComponent): the embedded font has no glyph for \(chars) — needed in \(placesText) place(s).\(example)")
        }
    }

    public enum AuditError: LocalizedError {
        case noFont(URL)

        public var errorDescription: String? {
            switch self {
            case .noFont(let url):
                return String(localized: "\(url.lastPathComponent) embeds no font, so a player has nothing to draw its subtitles with.")
            }
        }
    }

    /// Check one subtitle MXF: does every character in its document exist in
    /// the font(s) it carries?
    ///
    /// A document is satisfied if ANY embedded font can draw a character — a
    /// package may legitimately carry a second font for a second script, and
    /// failing that would be a false alarm.
    public static func audit(mxf url: URL, contentKey: Data? = nil) throws -> Finding? {
        try audit(mxf: url, resources:
            MXFKLVReader.extractTimedTextResources(from: url, contentKey: contentKey))
    }

    /// Same check, for an asset that may be encrypted with one of several keys.
    ///
    /// Tries plaintext first, then each key. An encrypted asset nobody can open
    /// is NOT silently passed: it comes back as `.unreadable`, because "we did
    /// not look" and "we looked and it was fine" must not produce the same
    /// (empty) result.
    public static func audit(mxf url: URL, candidateKeys: [Data]) -> Result {
        // The reader happily returns the ENCRYPTED bytes of an encrypted asset
        // — it is a KLV walker, not a decryptor — so "it read something" is not
        // "we can check it". Ciphertext produces an unparseable document and
        // unreadable fonts, which an earlier version of this swallowed into a
        // clean bill of health. Every attempt is therefore validated as a
        // document before it counts.
        for key in [nil] + candidateKeys.map(Optional.some) {
            guard let resources = try? MXFKLVReader.extractTimedTextResources(from: url,
                                                                              contentKey: key),
                  looksLikeXML(resources.xml)
            else { continue }
            do {
                return .checked(try audit(mxf: url, resources: resources))
            } catch {
                return .noFont
            }
        }
        return .unreadable
    }

    public enum Result: Sendable {
        /// The asset was read; nil means every character can be drawn.
        case checked(Finding?)
        /// Read, but it carries no font at all — a player has nothing to draw
        /// its subtitles with.
        case noFont
        /// Encrypted with a key we do not hold, so nothing can be said. NOT
        /// the same as "fine": the difference is the whole point of the enum.
        case unreadable
    }

    /// Whether these bytes are a timed-text document rather than the ciphertext
    /// of one.
    public static func looksLikeXML(_ data: Data) -> Bool {
        let head = data.prefix(256)
        guard let text = String(data: head, encoding: .utf8) else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("<?xml") || trimmed.hasPrefix("<Subtitle")
            || trimmed.hasPrefix("<DCSubtitle")
    }

    static func audit(mxf url: URL,
                      resources: MXFKLVReader.TimedTextResources) throws -> Finding? {
        try audit(document: resources.xml, fonts: resources.ancillaries, asset: url)
    }

    /// The check itself, for a document and its fonts already in hand.
    ///
    /// Separate from the MXF path because the fonts are not always inside the
    /// container: InterOp keeps them beside the subtitle XML as ordinary files,
    /// and a validator holds both before it can ask the question. Unreadable
    /// candidates are discarded here rather than by the caller, so "carries
    /// three fonts, none of them a font" cannot pass as covered.
    public static func audit(document xml: Data, fonts candidates: [Data],
                             asset url: URL) throws -> Finding? {
        let fonts = candidates.filter { DCPFontCoverage.isReadable(fontData: $0) }
        let text = documentText(xml)
        // Image-based subtitles (InterOp PNG spots) ask nothing of a font, so
        // a package that carries none is not thereby broken.
        guard !text.isEmpty else { return nil }
        guard !fonts.isEmpty else { throw AuditError.noFont(url) }

        var characters: [Character] = []
        var seen = Set<Character>()
        for line in text {
            for character in line where seen.insert(character).inserted {
                characters.append(character)
            }
        }

        // Missing from EVERY font is what "missing" means here.
        var missing = Set(DCPFontCoverage.missingCharacters(from: characters, fontData: fonts[0]))
        for font in fonts.dropFirst() where !missing.isEmpty {
            missing.formIntersection(DCPFontCoverage.missingCharacters(from: Array(missing),
                                                                       fontData: font))
        }
        guard !missing.isEmpty else { return nil }

        var occurrences = 0
        var firstText: String?
        for line in text where line.contains(where: { missing.contains($0) }) {
            occurrences += 1
            if firstText == nil { firstText = line }
        }
        // First-use order, so the report reads like the document.
        let ordered = characters.filter { missing.contains($0) }.map(String.init)
        return Finding(asset: url, missing: ordered,
                       occurrences: occurrences, firstText: firstText)
    }

    /// Every `<Text>` element's content, in document order.
    ///
    /// Deliberately not a full parse: the audit needs the characters a player
    /// would draw, and any element outside `<Text>` is markup a font is never
    /// asked to render.
    public static func documentText(_ xml: Data) -> [String] {
        guard let doc = try? UntrustedXML.document(data: xml),
              let root = doc.rootElement() else { return [] }
        var out: [String] = []
        func walk(_ element: XMLElement) {
            if element.localName == "Text" {
                let value = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !value.isEmpty { out.append(value) }
                return
            }
            for child in element.children ?? [] {
                if let child = child as? XMLElement { walk(child) }
            }
        }
        walk(root)
        return out
    }
}
