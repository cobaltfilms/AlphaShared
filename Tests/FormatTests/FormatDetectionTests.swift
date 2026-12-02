import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class FormatDetectionTests: XCTestCase {

    let srtContent = """
    1
    00:00:01,000 --> 00:00:04,000
    Hello world

    2
    00:00:05,000 --> 00:00:08,500
    Second subtitle line

    3
    00:00:09,160 --> 00:00:12,160
    Third subtitle
    """

    func testSRTCanImportMatches() {
        let data = srtContent.data(using: .utf8)!
        XCTAssertTrue(SRTImporter.canImport(data),
            "SRTImporter.canImport should return true for SRT data")
    }

    func testTXTCanImportRejectsSRTData() {
        let data = srtContent.data(using: .utf8)!
        XCTAssertFalse(TXTImporter.canImport(data),
            "TXTImporter.canImport must reject SRT data — SRT files must not be mis-detected as TXT")
    }

    func testDetectFormatAlwaysPicksSRT() {
        registerAllFormats()
        let data = srtContent.data(using: .utf8)!
        for _ in 0..<50 {
            guard let detected = FormatRegistry.shared.detectFormat(from: data) else {
                XCTFail("detectFormat returned nil for SRT data")
                return
            }
            XCTAssertEqual(detected.formatID, .srt,
                "detectFormat should always detect SRT data as SRT, got \(detected.formatName)")
        }
    }

    func testDetectFormatPicksTXTForTXTData() {
        registerAllFormats()
        let txt = "00:00:01,000 --> 00:00:04,000\nHello world\n\n00:00:05,000 --> 00:00:08,500\nSecond line\n"
        let data = txt.data(using: .utf8)!
        guard let detected = FormatRegistry.shared.detectFormat(from: data) else {
            XCTFail("detectFormat returned nil for TXT data")
            return
        }
        // TXT format data without SRT cue indices should be detected as TXT
        // (but SRT might also match, since SRT is tried first and its canImport
        //  would see "1" on first non-blank line... but this TXT doesn't start with "1")
        // Actually, SRT canImport requires the first non-blank line to be an integer.
        // This TXT starts with a timecode, so SRT won't match.
        XCTAssertEqual(detected.formatID, .txt,
            "TXT data without SRT indices should be detected as TXT, got \(detected.formatName)")
    }

    func testDirectSRTParseNoCueIndexLeak() throws {
        let data = srtContent.data(using: .utf8)!
        for _ in 0..<20 {
            let tracks = try SRTImporter.import(data)
            let subs = tracks[0].subtitles
            XCTAssertEqual(subs.count, 3)
            XCTAssertEqual(subs[0].plainText, "Hello world")
            XCTAssertEqual(subs[1].plainText, "Second subtitle line")
            XCTAssertEqual(subs[2].plainText, "Third subtitle")
        }
    }

    func testDetectFormatViaRegistryWithRealSRTFile() throws {
        registerAllFormats()
        let url = try PrivateFixtures.requireSample("srt/sample_B.srt")
        let data = try Data(contentsOf: url)
        guard let detected = FormatRegistry.shared.detectFormat(from: data) else {
            XCTFail("No format detected for the real SRT sample")
            return
        }
        XCTAssertEqual(detected.formatID, .srt,
            "The real SRT sample should be detected as SRT, got \(detected.formatName)")
    }
}
// MARK: - Extension collisions
//
// `.xml` is claimed by TTML, DCP SMPTE, DCP InterOp and xmeml. Resolving on
// extension alone handed every one of them to whichever registered first, so a
// DCP subtitle XML came back as an untitled TTML document named "TTML Import"
// with no language.

final class AmbiguousExtensionResolutionTests: XCTestCase {

    override func setUp() {
        super.setUp()
        registerAllFormats()
    }

    /// A real DCP subtitle XML from the private samples; skips without it.
    private func sample(_ name: String) throws -> Data {
        try Data(contentsOf: PrivateFixtures.requireSample("dcp_xml/\(name).xml"))
    }

    func testXMLIsClaimedByMoreThanOneImporter() {
        let claimants = FormatRegistry.shared.importers(forFileExtension: "xml")
        XCTAssertGreaterThan(claimants.count, 1,
                             "if xml stops being ambiguous this test is no longer proving anything")
    }

    func testDCPSubtitleXMLResolvesToTheDCPImporterNotTTML() throws {
        let data = try sample("sample_C_DCP_EN")
        let importer = FormatRegistry.shared.importer(forFileExtension: "xml", data: data)
        XCTAssertEqual(importer?.formatID, FormatID.dcp_smpte,
                       "an ST 428-7 <SubtitleReel> must not be parsed as TTML")
    }

    func testDCPSubtitleXMLKeepsItsLanguageAndTitle() throws {
        let data = try sample("sample_C_DCP_EN")
        let importer = try XCTUnwrap(
            FormatRegistry.shared.importer(forFileExtension: "xml", data: data))
        let tracks = try importer.import(data, options: nil)
        let track = try XCTUnwrap(tracks.first)

        XCTAssertEqual(track.language.rawValue, "en",
                       "the language is in the XML; losing it is what the TTML path did")
        XCTAssertNotEqual(track.name, "TTML Import",
                          "the giveaway that the wrong importer ran")
    }

    /// The other half: an extension only one format claims must still resolve
    /// on the extension, because some formats have no signature to sniff.
    func testUnambiguousExtensionStillResolvesByExtension() throws {
        let srt = Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8)
        let importer = FormatRegistry.shared.importer(forFileExtension: "srt", data: srt)
        XCTAssertEqual(importer?.formatID, FormatID.srt)
    }
}
