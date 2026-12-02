import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// A DCP states a Vposition on every `<Text>`. Re-exporting a cue must give
/// each line back the position it arrived with — the exporter used to throw
/// them away and restack the cue from its anchor by a fixed line height
/// (default 7 %), so a file authored with its lines 6 % apart was delivered
/// 7 % apart. Nothing reported it: the package was valid, just not the one
/// that was authored.
final class DCPPerLinePositionRoundTripTests: XCTestCase {

    private let reel = """
    <?xml version="1.0" encoding="UTF-8"?>
    <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
    <Id>urn:uuid:fafd925a-4ad6-422f-b4e1-c8e03d318e81</Id>
    <ContentTitleText>Round trip</ContentTitleText>
    <IssueDate>2026-09-01T00:00:00Z</IssueDate>
    <ReelNumber>1</ReelNumber><Language>en</Language>
    <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
    <StartTime>00:00:00:00</StartTime>
    <SubtitleList><Font ID="f"><Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
    <Text Vposition="15.0" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">The weather is calmer.</Text>
    <Text Vposition="9.0" Halign="center" Direction="ltr" Valign="bottom" Hposition="0.0">We have enough rope now.</Text>
    </Subtitle></Font></SubtitleList></SubtitleReel>
    """

    /// SMPTE spells it `Vposition`, InterOp `VPosition` — match either.
    private func vpositions(in xml: String) -> [String] {
        var out: [String] = []
        var rest = Substring(xml)
        while let r = rest.range(of: "vposition=\"", options: .caseInsensitive) {
            rest = rest[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") {
                out.append(String(rest[..<end]))
                rest = rest[end...]
            }
        }
        return out
    }

    /// 15 and 9 in, 15 and 9 out. Not 16 and 9.
    func testEachLineKeepsItsOwnVpositionThroughAnExport() throws {
        let tracks = try DCPSMPTEImporter.import(Data(reel.utf8))
        let data = try DCPSMPTEExporter.export(tracks, options: nil)
        let xml = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(vpositions(in: xml), ["15.0", "9.0"], xml)
    }

    /// The same through InterOp, which had the identical defect.
    func testInterOpAlsoKeepsEachLinesOwnVposition() throws {
        let tracks = try DCPSMPTEImporter.import(Data(reel.utf8))
        let data = try DCPInterOpExporter.export(tracks, options: nil)
        let xml = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(vpositions(in: xml), ["15.0", "9.0"], xml)
    }

    /// "From these settings" is the mode that deliberately replaces the
    /// authored layout, so there the dialog's line height still wins.
    func testFromTheseSettingsStillRestacksFromTheDialogLayout() throws {
        let tracks = try DCPSMPTEImporter.import(Data(reel.utf8))
        var opts = ExportOptions()
        opts.vPosition = 10
        opts.lineHeight = 8
        opts.extra["dcp_position_source"] = "settings"
        let xml = String(decoding: try DCPSMPTEExporter.export(tracks, options: opts), as: UTF8.self)
        XCTAssertEqual(vpositions(in: xml), ["18.0", "10.0"], xml)
    }
}
