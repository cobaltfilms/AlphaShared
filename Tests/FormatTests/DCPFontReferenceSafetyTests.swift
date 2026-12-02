import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// A DCP subtitle's font reference never becomes a path (security review
/// 2026-12-01, M2). `<LoadFont>urn:uuid:../../../.zshrc</LoadFont>` was kept
/// as `dcp_font_urn`, and the export named the font file after it, so the
/// app wrote the font's bytes over a file outside the export folder.
final class DCPFontReferenceSafetyTests: XCTestCase {

    private let fakeFont = Data([0x00, 0x01, 0x00, 0x00])

    private func smpte(loadFont: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
          <Id>urn:uuid:11111111-1111-1111-1111-111111111111</Id>
          <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
          <LoadFont ID="FontID">\(loadFont)</LoadFont>
          <SubtitleList><Font ID="FontID">
            <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00">
              <Text Vposition="10">Hello</Text></Subtitle>
          </Font></SubtitleList>
        </SubtitleReel>
        """.utf8)
    }

    private func interop(uri: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <DCSubtitle Version="1.0"><SubtitleID>11111111-1111-1111-1111-111111111111</SubtitleID>
          <LoadFont Id="Font1" URI="\(uri)"/>
          <Font Id="Font1"><Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:02:000">
            <Text VPosition="10">Hello</Text></Subtitle></Font>
        </DCSubtitle>
        """.utf8)
    }

    func testSMPTEFontURNThatIsNotAUUIDIsNotKept() throws {
        let tracks = try DCPSMPTEImporter.import(smpte(loadFont: "urn:uuid:../../../.zshrc"))
        XCTAssertNil(tracks.first?.metadata["dcp_font_urn"])

        var opts = ExportOptions()
        opts.fontData = fakeFont
        let result = try DCPSMPTEExporter.exportToFiles(tracks, options: opts)
        XCTAssertEqual(result.files.count, 2)
        for file in result.files { XCTAssertTrue(ExportResult.isSafeFilename(file.filename), file.filename) }
        XCTAssertNotNil(UUID(uuidString: result.files[1].filename))
    }

    func testSMPTEFontURNThatIsAUUIDStillRoundTrips() throws {
        let urn = "urn:uuid:921d7ba6-69cb-4191-8e9c-657e10b41e8a"
        let tracks = try DCPSMPTEImporter.import(smpte(loadFont: urn))
        XCTAssertEqual(tracks.first?.metadata["dcp_font_urn"], urn)
        var opts = ExportOptions()
        opts.fontData = fakeFont
        let result = try DCPSMPTEExporter.exportToFiles(tracks, options: opts)
        XCTAssertEqual(result.files[1].filename, "921d7ba6-69cb-4191-8e9c-657e10b41e8a")
    }

    /// A project file can carry the metadata without any import: the export
    /// checks it too, and so does an option a caller passes.
    func testSMPTEExportIgnoresAPathInMetadataOrOptions() throws {
        var track = try XCTUnwrap(DCPSMPTEImporter.import(smpte(loadFont: "urn:uuid:921d7ba6-69cb-4191-8e9c-657e10b41e8a")).first)
        track.metadata["dcp_font_urn"] = "urn:uuid:../../Library/LaunchAgents/x.plist"
        var opts = ExportOptions()
        opts.fontData = fakeFont
        var result = try DCPSMPTEExporter.exportToFiles([track], options: opts)
        XCTAssertEqual(result.files[1].filename, "d86e5ebf-8697-4f0d-b44f-b78a64437d36")
        let xml = String(decoding: result.files[0].data, as: UTF8.self)
        XCTAssertFalse(xml.contains("LaunchAgents"))

        opts.extra["dcp_font_urn"] = "../../evil"
        result = try DCPSMPTEExporter.exportToFiles([track], options: opts)
        XCTAssertEqual(result.files[1].filename, "d86e5ebf-8697-4f0d-b44f-b78a64437d36")
    }

    func testInterOpFontURIThatIsAPathIsNotKept() throws {
        let tracks = try DCPInterOpImporter.import(interop(uri: "../../../../.zshrc"))
        XCTAssertNil(tracks.first?.metadata["dcp_font_uri"])
        var track = try XCTUnwrap(tracks.first)
        track.metadata["dcp_font_uri"] = "../outside.ttf"
        XCTAssertEqual(DCPInterOpExporter.interopFontURI(track: track, opts: ExportOptions()), "font.ttf")

        var opts = ExportOptions()
        opts.fontData = fakeFont
        let result = try DCPInterOpExporter.exportToFiles([track], options: opts)
        XCTAssertEqual(result.files.map(\.filename).last, "font.ttf")

        let kept = try DCPInterOpImporter.import(interop(uri: "Arial.ttf"))
        XCTAssertEqual(kept.first?.metadata["dcp_font_uri"], "Arial.ttf")
    }

    func testSafeFilenameRule() {
        for good in ["font.ttf", "921d7ba6-69cb-4191-8e9c-657e10b41e8a", "...ttf", "a b.xml"] {
            XCTAssertTrue(ExportResult.isSafeFilename(good), good)
        }
        for bad in ["", ".", "..", "../x", "a/b", "/etc/hosts", "x/", "a\0b"] {
            XCTAssertFalse(ExportResult.isSafeFilename(bad), bad)
        }
        let result = ExportResult(files: [.init(filename: "ok.xml", data: Data()),
                                          .init(filename: "../../x", data: Data())])
        XCTAssertThrowsError(try result.checkFilenames())
    }
}
