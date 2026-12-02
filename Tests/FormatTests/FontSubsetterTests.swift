import XCTest
import CoreGraphics
import CoreText
import AlphaSubCore
@testable import AlphaSubFormats

final class FontSubsetterTests: XCTestCase {

    /// A real TrueType font shipped with macOS (Arial is the InterOp default
    /// in the field and exactly the 770 KB case that exceeds the 640 KB cap).
    private func loadSystemTTF() throws -> Data {
        let candidates = [
            "/System/Library/Fonts/Supplemental/Arial.ttf",
            "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
            "/System/Library/Fonts/Supplemental/Tahoma.ttf",
            "/Library/Fonts/Arial.ttf",
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        }
        throw XCTSkip("no system TTF available for subsetting test")
    }

    private func makeTracks(text: String) -> [Track] {
        [Track(name: "T", subtitles: [
            Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
                     endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: text)])
        ])]
    }

    func testSubsetShrinksFontAndKeepsUsedGlyphs() throws {
        let original = try loadSystemTTF()
        let text = "Père Noël — déjà vu! Ça t’étonne? 0123456789"
        let chars = FontSubsetter.charactersUsed(in: makeTracks(text: text))

        let subset = try FontSubsetter.subset(fontData: original, keepingCharacters: chars)

        XCTAssertLessThan(subset.count, original.count,
            "subset must be smaller than the original")
        XCTAssertLessThanOrEqual(subset.count, 640 * 1024,
            "a text subset of a system font must fit the InterOp 640 KB cap")

        // Re-load and verify every used character still maps to a real glyph.
        let provider = try XCTUnwrap(CGDataProvider(data: subset as CFData))
        let cgFont = try XCTUnwrap(CGFont(provider), "subset font must load")
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, 12, nil, nil)
        for ch in text where !ch.isWhitespace {
            for scalar in ch.unicodeScalars where scalar.value <= 0xFFFF {
                var chars = [UniChar(scalar.value)]
                var glyphs = [CGGlyph(0)]
                XCTAssertTrue(CTFontGetGlyphsForCharacters(ctFont, &chars, &glyphs, 1)
                              && glyphs[0] != 0,
                    "missing glyph for '\(ch)' (U+\(String(scalar.value, radix: 16)))")
            }
        }
    }

    func testCharactersUsedIncludesTextAndASCIISafety() {
        let chars = FontSubsetter.charactersUsed(in: makeTracks(text: "Šeherezáda ♪"))
        XCTAssertTrue(chars.contains("Š"))
        XCTAssertTrue(chars.contains("♪"))
        XCTAssertTrue(chars.contains("A"))   // ASCII safety set
        XCTAssertTrue(chars.contains("9"))
        XCTAssertTrue(chars.contains("\u{00A0}"))
    }

    func testRejectsNonTrueTypeData() {
        XCTAssertThrowsError(try FontSubsetter.subset(
            fontData: Data("not a font at all".utf8),
            keepingCharacters: ["A"]))
    }

    /// RP 428-22 Table 1: a font's first four glyphs are .notdef, .null
    /// (U+0000), CR (U+000D) and space. A subset used to keep only .notdef in
    /// place, followed by whatever the text used.
    func testSubsetStartsWithTheFourRequiredGlyphs() throws {
        let text = "Bonjour"
        let subset = try FontSubsetter.subset(fontData: loadSystemTTF(),
            keepingCharacters: FontSubsetter.charactersUsed(in: makeTracks(text: text)))
        let cmap = try FontSubsetter.glyphMapping(fontData: subset)
        XCTAssertEqual(cmap[0x0000], 1, ".null must be glyph 1")
        XCTAssertEqual(cmap[0x000D], 2, "CR must be glyph 2")
        XCTAssertEqual(cmap[0x0020], 3, "space must be glyph 3")
        XCTAssertEqual(try FontSubsetter.glyphByteCount(fontData: subset, glyph: 1), 0, ".null draws nothing")
        XCTAssertEqual(try FontSubsetter.glyphByteCount(fontData: subset, glyph: 2), 0, "CR draws nothing")
        // …and the text itself still maps to real outlines after the reorder.
        for scalar in text.unicodeScalars {
            let gid = try XCTUnwrap(cmap[UInt16(scalar.value)], "\(scalar) lost its glyph")
            XCTAssertGreaterThan(gid, 3)
            XCTAssertGreaterThan(try FontSubsetter.glyphByteCount(fontData: subset, glyph: gid), 0)
        }
    }
}
