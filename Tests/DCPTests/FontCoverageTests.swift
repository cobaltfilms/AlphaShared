import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite
@testable import AlphaSubDCPRead

// MARK: - The font has to contain the letters
//
// A DCP carries its own font, and a supplier's is often a SUBSET: Arial cut
// down to what one language needed. Put another language's text in front of it
// and the projector draws nothing.
//
// Typical case: a Dutch subtitle asset paired with a font subset cut for an
// English one. easyDCP fails such a package with
//
//   Code 35158: One or more characters required by the timed text are missing
//   in the Font file. Missing characters: …
//
// even when each XML was originally paired with a font that covered it.

final class FontCoverageTests: XCTestCase {

    /// A full system font, which covers Latin-1 and then some.
    private func arial() throws -> Data {
        for path in ["/Library/Fonts/Arial.ttf", "/System/Library/Fonts/Supplemental/Arial.ttf",
                     "/System/Library/Fonts/Helvetica.ttc"] {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)) { return data }
        }
        throw XCTSkip("no full system font on this machine")
    }

    /// An English-only subset font, when one is reachable: a file named as
    /// below in the folder `ALPHASUB_TEST_SUBS` points at.
    private func englishSubset() throws -> Data {
        guard let dir = ProcessInfo.processInfo.environment["ALPHASUB_TEST_SUBS"] else {
            throw XCTSkip("ALPHASUB_TEST_SUBS not set")
        }
        let url = URL(fileURLWithPath: dir)
            .appendingPathComponent("603d2148-d795-48c6-ad83-b570bb2322ae")
        guard let data = try? Data(contentsOf: url) else {
            throw XCTSkip("the English subset font is not in \(dir)")
        }
        return data
    }

    private func track(_ lines: [String]) -> Track {
        var t = Track(name: "T", language: LanguageCode("nl"))
        t.subtitles = lines.enumerated().map { index, line in
            Subtitle(startTime: Timecode.fromSeconds(Double(index), frameRate: .fps24),
                     endTime: Timecode.fromSeconds(Double(index) + 1, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: line)])
        }
        return t
    }

    // MARK: An English subset against Dutch text

    /// The four characters an English-only subset lacks for this Dutch text
    /// (a subset cut for plain English covers none of them).
    func testTheEnglishSubsetCannotDrawTheDutchText() throws {
        let font = try englishSubset()
        let dutch = track([
            "We hebben nieuwe ideeën.",
            "DE ZEVEN ZEEËN",
            "\"Een glas voor de garçon, graag.\"",
            "Ze was erg geïnteresseerd, toch, Anouk?",
        ])
        let gap = try XCTUnwrap(DCPFontCoverage.gap(for: dutch, fontData: font),
                                "this font is missing four characters this text uses")
        XCTAssertEqual(Set(gap.missing.map(String.init)), ["ë", "Ë", "ç", "ï"])
        XCTAssertEqual(gap.affectedCues, 4)
        XCTAssertEqual(gap.firstCueNumber, 1)
        XCTAssertTrue(gap.message.contains("'ë'"), gap.message)
    }

    /// The same subset is perfectly good for the text it was cut for — the
    /// check must not cry wolf over an ordinary subset font.
    func testTheSameSubsetIsFineForItsOwnLanguage() throws {
        let font = try englishSubset()
        let english = track(["I'm on the train now.", "You were very brave then."])
        XCTAssertNil(DCPFontCoverage.gap(for: english, fontData: font))
    }

    /// A full font covers the Dutch text, which is why falling back to one
    /// produces a package that plays.
    func testAFullFontCoversIt() throws {
        let font = try arial()
        let dutch = track(["We hebben nieuwe ideeën.", "Ze was erg geïnteresseerd."])
        XCTAssertNil(DCPFontCoverage.gap(for: dutch, fontData: font))
    }

    // MARK: Choosing a font

    func testThePreferredFontWinsWhenItCovers() throws {
        let full = try arial()
        let dutch = track(["ideeën"])
        let choice = try XCTUnwrap(DCPFontCoverage.firstCovering(
            track: dutch, candidates: [("Preferred", full), ("Other", full)]))
        XCTAssertEqual(choice.choice.name, "Preferred")
        XCTAssertNil(choice.gap, "no gap to report when the first choice covers")
    }

    /// The point of the fallback: a package that renders beats a package with
    /// the intended typeface and no glyphs — and the caller is told.
    func testAFallbackIsUsedWhenThePreferredFontCannotDrawIt() throws {
        let subset = try englishSubset()
        let full = try arial()
        let dutch = track(["ideeën"])
        let choice = try XCTUnwrap(DCPFontCoverage.firstCovering(
            track: dutch, candidates: [("Subset", subset), ("Arial", full)]))
        XCTAssertEqual(choice.choice.name, "Arial")
        XCTAssertNotNil(choice.gap, "the operator has to learn the first font was refused")
        XCTAssertTrue(choice.gap?.missing.contains("ë") ?? false)
    }

    /// When nothing covers, something is still written — with the fault named.
    func testWhenNothingCoversTheFirstReadableFontIsUsedAndReported() throws {
        let subset = try englishSubset()
        let dutch = track(["ideeën"])
        let choice = try XCTUnwrap(DCPFontCoverage.firstCovering(
            track: dutch, candidates: [("Subset", subset)]))
        XCTAssertEqual(choice.choice.name, "Subset")
        XCTAssertNotNil(choice.gap)
    }

    func testGarbageIsNotAFont() {
        XCTAssertFalse(DCPFontCoverage.isReadable(fontData: Data("not a font".utf8)))
    }

    /// Whitespace is not a letter: a font missing a space glyph is not a fault,
    /// and reporting one would bury the real finding.
    func testWhitespaceIsNotReportedMissing() throws {
        let font = try arial()
        let t = track(["two words", "line\nbreak"])
        XCTAssertNil(DCPFontCoverage.gap(for: t, fontData: font))
    }
}

// MARK: - Auditing a finished asset
//
// The check as it applies to a subtitle MXF that already exists — a supplier's
// passthrough asset, or one being validated. `ALPHASUB_TEST_SUBMXF` points at
// a Dutch subtitle asset whose font lacks ë, Ë, ç and ï.

final class SubtitleAssetAuditTests: XCTestCase {

    func testADutchAssetWithAShortFontIsCaught() throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHASUB_TEST_SUBMXF"] else {
            throw XCTSkip("ALPHASUB_TEST_SUBMXF not set")
        }
        let url = URL(fileURLWithPath: path)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path))

        // The asset is encrypted; its key comes from the package's own digest.
        let key = ProcessInfo.processInfo.environment["ALPHASUB_TEST_SUBKEY"]
            .flatMap(DCPPackageWriter.keyBytes)
        guard case .checked(let found) = DCPSubtitleAssetAudit.audit(
            mxf: url, candidateKeys: [key].compactMap { $0 }) else {
            return XCTFail("the asset could not be read — the audit must not pass it silently")
        }
        let finding = try XCTUnwrap(found, "easyDCP fails such an asset; the audit has to agree")
        XCTAssertEqual(Set(finding.missing), ["ë", "Ë", "ç", "ï"],
                       "the four characters the asset's font lacks")
        XCTAssertGreaterThan(finding.occurrences, 15, "the asset uses them more than 15 times")
        XCTAssertTrue(finding.message.contains("no glyph"), finding.message)
    }
}
