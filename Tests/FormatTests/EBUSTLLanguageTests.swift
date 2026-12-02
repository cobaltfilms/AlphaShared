import XCTest
import AlphaSubCore
import AlphaSubLanguage
@testable import AlphaSubFormats

final class EBUSTLLanguageTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        LanguageBaliseWiring.install()
    }

    private func makeTrack(language: String, frameRate: FrameRate = .fps25) -> Track {
        Track(
            name: "Test",
            language: LanguageCode(language),
            subtitles: [
                Subtitle(
                    startTime: Timecode(h: 0, m: 0, s: 0, f: 0, frameRate: frameRate),
                    endTime:   Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: frameRate),
                    textBlocks: [TextBlock(plainText: "Hello")]
                )
            ]
        )
    }

    /// Read the EBU Language Code field (2 hex chars at GSI offset 14).
    private func languageCode(_ data: Data) -> String {
        let lo = data.startIndex + 14
        return String(data: data[lo ..< lo + 2], encoding: .ascii) ?? ""
    }

    func testExportGermanUsesLC08() throws {
        let data = try EBUSTLExporter.export([makeTrack(language: "de")], options: ExportOptions())
        XCTAssertEqual(languageCode(data), "08", "German should be EBU LC 08")
    }

    func testExportEnglishUsesLC09() throws {
        let data = try EBUSTLExporter.export([makeTrack(language: "en")], options: ExportOptions())
        XCTAssertEqual(languageCode(data), "09")
    }

    func testExportFrenchUsesLC0F() throws {
        let data = try EBUSTLExporter.export([makeTrack(language: "fr")], options: ExportOptions())
        XCTAssertEqual(languageCode(data), "0F", "French should be EBU LC 0F")
    }

    func testExportEmptyLanguageFallsBackToZero() throws {
        let data = try EBUSTLExporter.export([makeTrack(language: "")], options: ExportOptions())
        XCTAssertEqual(languageCode(data), "00", "Unset language should be LC 00")
    }

    /// GSI numeric fields MUST be ASCII digits — a conformant reader does int()
    /// on them. This is the bug that made Rougegorge throw on AlphaSub exports.
    func testGSINumericFieldsAreASCIIDigits() throws {
        let data = try EBUSTLExporter.export([makeTrack(language: "fr")], options: ExportOptions())
        func field(_ start: Int, _ len: Int) -> String {
            let lo = data.startIndex + start
            return String(data: data[lo ..< lo + len], encoding: .ascii) ?? ""
        }
        XCTAssertEqual(field(0, 3), "850", "CPN")
        XCTAssertTrue(field(238, 5).allSatisfy(\.isNumber), "TNB must be digits: \(field(238,5))")
        XCTAssertTrue(field(243, 5).allSatisfy(\.isNumber), "TNS must be digits: \(field(243,5))")
        XCTAssertTrue(field(251, 2).allSatisfy(\.isNumber), "MNC must be digits: \(field(251,2))")
        XCTAssertEqual(field(253, 2), "23", "MNR fixed at 23")
        XCTAssertEqual(field(238, 5), "00001", "one subtitle")
    }
}
