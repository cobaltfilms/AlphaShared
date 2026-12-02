import Foundation
import CoreGraphics
import CoreText
import AlphaSubCore

// MARK: - Does the embedded font contain the letters the subtitles use?
//
// A DCP carries its own font, and a supplier's font is often a SUBSET — Arial
// cut down to the characters one language needed. Put another language's text
// in front of it and the projector has nothing to draw: easyDCP fails the
// package with "One or more characters required by the timed text are missing
// in the Font file", and the reel is rejected after the master was made.
//
// The typical case is a subset cut for one language paired with text in
// another: an English subset has no 'ë', 'ï', 'ç' or 'Ë', which Dutch text
// uses. Nothing downstream compares the two unless something is made to.
//
// CoreText answers the question directly — a glyph of 0 is "this font cannot
// draw this character" — so there is no cmap parsing here to get subtly wrong.

public enum DCPFontCoverage {

    /// What a font cannot draw, and where the text needs it.
    public struct Gap: Equatable, Sendable {
        /// The characters the font has no glyph for, in first-use order.
        public let missing: [Character]
        /// The first cue that needs one, for the operator to look at.
        public let firstCueNumber: Int?
        public let firstCueText: String?
        /// How many cues are affected in total.
        public let affectedCues: Int

        public init(missing: [Character], firstCueNumber: Int?,
                    firstCueText: String?, affectedCues: Int) {
            self.missing = missing
            self.firstCueNumber = firstCueNumber
            self.firstCueText = firstCueText
            self.affectedCues = affectedCues
        }

        /// One sentence an operator can act on, in the shape easyDCP words it.
        public var message: String {
            let chars = missing.map { "'\($0)'" }.joined(separator: ", ")
            let where_ = firstCueNumber.map { " First at cue \($0)." } ?? ""
            let cuesText = "\(affectedCues)"
            return String(localized: "The embedded font has no glyph for \(chars). \(cuesText) cue(s) need them.\(where_) A projector draws nothing in their place, and easyDCP fails the package.")
        }
    }

    /// The characters `font` cannot draw, out of `characters`.
    ///
    /// Whitespace and control characters are ignored: a font need not carry a
    /// glyph for a line break, and a missing space is not a missing letter.
    public static func missingCharacters(from characters: some Sequence<Character>,
                                         fontData: Data) -> [Character] {
        guard let provider = CGDataProvider(data: fontData as CFData),
              let cgFont = CGFont(provider) else {
            // An unreadable font is not "fully covering" — but it is a
            // different fault, and the caller distinguishes them by asking
            // `isReadable` first.
            return []
        }
        let font = CTFontCreateWithGraphicsFont(cgFont, 42, nil, nil)

        var missing: [Character] = []
        var seen = Set<Character>()
        for character in characters {
            guard seen.insert(character).inserted else { continue }
            guard !character.unicodeScalars.allSatisfy({
                CharacterSet.whitespacesAndNewlines.contains($0)
                    || CharacterSet.controlCharacters.contains($0)
            }) else { continue }

            // UTF-16 because that is what CoreText maps; a character outside
            // the BMP arrives as a surrogate pair and needs both halves mapped.
            let utf16 = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            let mapped = CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count)
            if !mapped || glyphs.contains(0) {
                missing.append(character)
            }
        }
        return missing
    }

    /// Whether these bytes are a font at all.
    public static func isReadable(fontData: Data) -> Bool {
        guard let provider = CGDataProvider(data: fontData as CFData) else { return false }
        return CGFont(provider) != nil
    }

    /// Check a track's text against the font about to be embedded with it.
    ///
    /// Returns nil when every character can be drawn — the common case, and the
    /// one that must cost nothing to confirm.
    public static func gap(for track: Track, fontData: Data) -> Gap? {
        var characters: [Character] = []
        var seen = Set<Character>()
        for cue in track.subtitles {
            for character in cue.plainText where seen.insert(character).inserted {
                characters.append(character)
            }
        }
        let missing = missingCharacters(from: characters, fontData: fontData)
        guard !missing.isEmpty else { return nil }

        let missingSet = Set(missing)
        var affected = 0
        var firstNumber: Int?
        var firstText: String?
        for (index, cue) in track.subtitles.enumerated()
        where cue.plainText.contains(where: { missingSet.contains($0) }) {
            affected += 1
            if firstNumber == nil {
                firstNumber = index + 1
                firstText = cue.plainText
            }
        }
        return Gap(missing: missing, firstCueNumber: firstNumber,
                   firstCueText: firstText, affectedCues: affected)
    }

    /// Pick the first font that can draw everything this track needs.
    ///
    /// Order matters: the font the operator or the source asked for comes
    /// first, because a package should carry the typeface it was designed with.
    /// A fallback is only reached when the preferred font would produce a
    /// package a projector cannot render — at which point the right typeface is
    /// worth less than a readable subtitle, and the caller says so in a warning.
    public static func firstCovering(track: Track,
                                     candidates: [(name: String, data: Data)])
        -> (choice: (name: String, data: Data), gap: Gap?)? {
        guard !candidates.isEmpty else { return nil }
        var firstGap: Gap?
        for candidate in candidates {
            guard isReadable(fontData: candidate.data) else { continue }
            if let gap = gap(for: track, fontData: candidate.data) {
                if firstGap == nil { firstGap = gap }
                continue
            }
            return (candidate, firstGap)
        }
        // Nothing covers it: hand back the first readable candidate with the
        // gap, so the caller writes SOMETHING and reports precisely what is
        // wrong with it.
        for candidate in candidates where isReadable(fontData: candidate.data) {
            return (candidate, firstGap ?? gap(for: track, fontData: candidate.data))
        }
        return nil
    }
}
