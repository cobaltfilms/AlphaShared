import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Crafted fonts and Annotation Edit projects are refused with an error
/// instead of crashing the app (security review 2026-12-02, L-1).
final class CraftedFontAndProjectTests: XCTestCase {

    // MARK: Fonts

    private func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private func be32(_ v: Int) -> [UInt8] { be16(v >> 16 & 0xFFFF) + be16(v & 0xFFFF) }

    /// A TrueType directory whose tables are each `(offset, length)`.
    private func font(_ tables: [(String, Int, Int)], size: Int) -> Data {
        var f = be32(0x0001_0000) + be16(tables.count) + [0, 0, 0, 0, 0, 0]
        for (tag, offset, length) in tables { f += Array(tag.utf8) + be32(0) + be32(offset) + be32(length) }
        f += [UInt8](repeating: 0, count: max(0, size - f.count))
        return Data(f)
    }

    private let required = ["head", "maxp", "loca", "glyf", "cmap", "hhea", "hmtx"]

    /// The directory bounded each table by the file, not by the fields read
    /// from it: every required table four bytes long, at the very end, sent
    /// the reads for `head`, `maxp`, `hhea` and `cmap` past the data.
    func testTablesTooShortForTheirFieldsAreRefused() {
        let size = 4_096
        let data = font(required.map { ($0, size - 4, 4) }, size: size)
        XCTAssertThrowsError(try FontSubsetter.subset(fontData: data, keepingCharacters: ["A"]))
    }

    /// A loca or hmtx shorter than the glyph and metric counts claim.
    func testCountsPastTheirTablesAreRefused() {
        var data = [UInt8](font(required.map { ($0, 200, 100) }, size: 400))
        // maxp.numGlyphs (table offset + 4) = 0xFFFF, hhea.numberOfHMetrics
        // (offset + 34) = 0xFFFF: both far past a 100-byte table.
        data[204] = 0xFF; data[205] = 0xFF
        data[234] = 0xFF; data[235] = 0xFF
        XCTAssertThrowsError(try FontSubsetter.subset(fontData: Data(data), keepingCharacters: ["A"]))
    }

    /// Overlapping tables, and a cmap whose subtable sits so near the end of
    /// the file that its segment arrays run past it.
    func testACmapSubtablePastItsTableIsSkipped() {
        let size = 700 * 1024
        let cmapAt = 1_024
        var data = [UInt8](font(required.map { $0 == "cmap" ? ($0, cmapAt, size - cmapAt) : ($0, 0, size) }, size: size))
        let sub = size - 8
        data.replaceSubrange((cmapAt + 2)..<(cmapAt + 4), with: be16(1))                          // one record
        data.replaceSubrange((cmapAt + 4)..<(cmapAt + 12), with: be16(3) + be16(1) + be32(sub - cmapAt))
        data.replaceSubrange(sub..<(sub + 2), with: be16(4))                                       // format 4
        data.replaceSubrange((sub + 6)..<(sub + 8), with: be16(0xFFFE))                            // segCountX2
        XCTAssertThrowsError(try FontSubsetter.subset(fontData: Data(data), keepingCharacters: ["A"]))
    }

    // MARK: Annotation Edit (.mvtt)

    /// A keyed archive written by hand. XML property lists spell a UID as a
    /// `CF$UID` dictionary, which the unarchiver turns back into one.
    private func archive(_ objects: [Any], top: [String: Any]) throws -> Data {
        let root: [String: Any] = ["$archiver": "NSKeyedArchiver", "$version": 100_000, "$top": top, "$objects": objects]
        return try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }
    private func uid(_ n: Int) -> [String: Int] { ["CF$UID": n] }
    private func classInfo(_ name: String) -> [String: Any] { ["$classname": name, "$classes": [name, "NSObject"]] }

    /// Secure decoding with `.setErrorAndReturn` still RAISES on this one —
    /// NSRangeException from inside `decodeObject` — and an uncaught
    /// NSException ended the app.
    func testAnArchiveThatRaisesIsAnImportError() throws {
        // A cue whose attributed text has runs pointing past its attribute table.
        let badRuns = try archive([
            "$null",
            ["$class": uid(2), "NS.objects": [uid(3)]],                          // 1 tracks
            classInfo("NSArray"),                                                // 2
            ["$class": uid(4), "textBoxEntries": uid(5)],                        // 3 TrackEntry
            classInfo("TrackEntry"),                                             // 4
            ["$class": uid(2), "NS.objects": [uid(6)]],                          // 5
            ["$class": uid(7), "start": uid(13), "end": uid(14), "textEntry": uid(8)], // 6 TextBoxEntry
            classInfo("TextBoxEntry"),                                           // 7
            ["$class": uid(9), "NSString": uid(10), "NSAttributeInfo": uid(11), "NSAttributes": uid(12)],
            classInfo("NSAttributedString"),                                     // 9
            "abc",                                                               // 10
            Data([0x7F, 0x7F, 0x05]),                                            // 11
            ["$class": uid(2), "NS.objects": [Any]()],                           // 12
            0,                                                                   // 13
            600,                                                                 // 14
        ], top: ["tracks": uid(1)])

        XCTAssertThrowsError(try AnnotationEditImporter.import(badRuns, options: nil)) { error in
            XCTAssertTrue(error is FormatError, "\(error)")
        }
    }

    /// The same hand-made archive, well formed, still imports.
    func testAWellFormedHandMadeArchiveImports() throws {
        let data = try archive([
            "$null",
            ["$class": uid(2), "NS.objects": [uid(3)]],
            classInfo("NSArray"),
            ["$class": uid(4), "textBoxEntries": uid(5), "title": uid(8)],
            classInfo("TrackEntry"),
            ["$class": uid(2), "NS.objects": [uid(6)]],
            ["$class": uid(7), "start": uid(10), "end": uid(11), "textEntry": uid(9)],
            classInfo("TextBoxEntry"),
            "Demo",
            "Hello",
            600,
            1_200,
        ], top: ["tracks": uid(1)])
        let tracks = try AnnotationEditImporter.import(data, options: ImportOptions(targetFrameRate: .fps25))
        XCTAssertEqual(tracks.first?.subtitles.first?.plainText, "Hello")
        XCTAssertEqual(tracks.first?.subtitles.first?.startTime.totalFrames, 25)
    }
}
