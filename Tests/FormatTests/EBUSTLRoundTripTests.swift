import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

/// Verifies EBU STL conformance against a real-world broadcast-delivery
/// reference file (a private sample), plus AlphaSub's own export → import
/// round-trip.
final class EBUSTLRoundTripTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func loadReference() throws -> Data {
        try Data(contentsOf: PrivateFixtures.requireSample("reference_FR.stl"))
    }

    func testReferenceDetectsAsSTL() throws {
        let data = try loadReference()
        XCTAssertTrue(EBUSTLImporter.canImport(data))
    }

    func testReferenceImportsAsFrench() throws {
        let data = try loadReference()
        let tracks = try EBUSTLImporter.import(data)
        XCTAssertEqual(tracks.first?.language.rawValue, "fr",
                       "Reference LC field is 0F (French) — must not import as Turkish")
    }

    func testReferenceDecodesAccentsViaISO6937() throws {
        let data = try loadReference()
        let tracks = try EBUSTLImporter.import(data)
        let allText = (tracks.first?.subtitles ?? []).flatMap { $0.textBlocks }.map(\.plainText).joined(separator: "\n")
        // ISO 6937 0xC1+'e' = è. The old Latin-1 path produced "Áe" instead.
        XCTAssertTrue(allText.contains("è"),
                      "Expected ISO 6937-decoded 'è', got: \(allText.prefix(200))")
        XCTAssertFalse(allText.contains("Á"), "Latin-1 mojibake must be gone")
    }

    func testExportImportRoundTripPreservesTimingAndText() throws {
        let fr = FrameRate.fps25
        let track = Track(
            name: "RT",
            language: LanguageCode("fr"),
            subtitles: [
                Subtitle(startTime: Timecode(h: 0, m: 1, s: 2, f: 3, frameRate: fr),
                         endTime: Timecode(h: 0, m: 1, s: 5, f: 10, frameRate: fr),
                         textBlocks: [TextBlock(plainText: "Élève à l'école"),
                                      TextBlock(plainText: "Ça va")]),
            ]
        )
        let data = try EBUSTLExporter.export([track], options: ExportOptions(sourceFrameRate: fr))
        let back = try EBUSTLImporter.import(data)
        let sub = try XCTUnwrap(back.first?.subtitles.first)
        XCTAssertEqual(sub.startTime.components.h, 0)
        XCTAssertEqual(sub.startTime.components.m, 1)
        XCTAssertEqual(sub.startTime.components.s, 2)
        XCTAssertEqual(sub.startTime.components.f, 3)
        XCTAssertEqual(sub.endTime.components.s, 5)
        XCTAssertEqual(sub.endTime.components.f, 10)
        let text = sub.textBlocks.map(\.plainText).joined(separator: "\n")
        XCTAssertEqual(text, "Élève à l'école\nÇa va")
        XCTAssertEqual(back.first?.language.rawValue, "fr")
    }

    func testItalicRoundTrip() throws {
        let fr = FrameRate.fps25
        let track = Track(
            name: "IT", language: LanguageCode("en"),
            subtitles: [
                Subtitle(startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: fr),
                         endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: fr),
                         textBlocks: [TextBlock(segments: [
                            TextSegment(text: "normal "),
                            TextSegment(text: "italic", style: .italic)])])
            ]
        )
        let data = try EBUSTLExporter.export([track], options: ExportOptions(sourceFrameRate: fr))
        let back = try EBUSTLImporter.import(data)
        let segs = try XCTUnwrap(back.first?.subtitles.first?.textBlocks.first?.segments)
        XCTAssertTrue(segs.contains { $0.style.contains(.italic) && $0.text.contains("italic") })
        XCTAssertTrue(segs.contains { !$0.style.contains(.italic) && $0.text.contains("normal") })
    }
}
