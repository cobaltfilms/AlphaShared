import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Every XML subtitle importer refuses an external file entity and a nested
/// entity bomb (security review 2026-12-01, M1). Before, TTML, FCPXML, xmeml
/// and both DCP dialects parsed with `options: []`: the entity's file text
/// arrived in the imported cues, and the bomb expanded without limit.
///
/// TEST SAFETY: the bomb these importers are given has three levels (10⁴
/// characters at most). The original eight-level payload expands to 10⁸
/// characters; if the guard ever regressed, five importers handed that would
/// expand gigabytes and hang CI instead of failing it. The guard refuses any
/// entity declaration whatever its size, so the small one tests the same thing
/// (the full-size payload is checked, without parsing, in UntrustedXMLTests).
/// Run serially: `swift test --filter UntrustedXML`, no `--parallel`.
final class UntrustedXMLImportTests: XCTestCase {

    private var dir: URL!
    private var secret: URL!
    private let secretText = "SECRET-KEY-MATERIAL-1234"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("untrusted-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        secret = dir.appendingPathComponent("leaf.key")
        try Data(secretText.utf8).write(to: secret)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// `body` with `&x;` in a cue's text, under a DOCTYPE that declares it.
    private func withEntity(root: String, declarations: String, body: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE \(root) [ \(declarations) ]>
        \(body)
        """.utf8)
    }

    private var external: String { "<!ENTITY x SYSTEM \"\(secret.absoluteString)\">" }

    /// Three levels of ten: 10⁴ characters. Never the original eight (10⁸).
    private var bomb: String {
        let levels = 3
        var s = "<!ENTITY a \"aaaaaaaaaa\">"
        var previous = "a"
        for i in 1...levels {
            s += "<!ENTITY b\(i) \"" + String(repeating: "&\(previous);", count: 10) + "\">"
            previous = "b\(i)"
        }
        return s + "<!ENTITY x \"&\(previous);\">"
    }

    private struct Family {
        let name: String
        let root: String
        let body: String
        let importer: (Data) throws -> [Track]
    }

    private var families: [Family] {
        [
            Family(name: "TTML", root: "tt", body: """
                <tt xmlns="http://www.w3.org/ns/ttml" xml:lang="en"><body><div>
                <p begin="00:00:01.000" end="00:00:02.000">&x;</p></div></body></tt>
                """, importer: { try TTMLImporter.import($0) }),
            Family(name: "FCPXML", root: "fcpxml", body: """
                <fcpxml version="1.9"><library><event><project name="p"><sequence>
                <spine><title offset="0s" duration="2s" name="t"><text>&x;</text></title></spine>
                </sequence></project></event></library></fcpxml>
                """, importer: { try FCPXMLImporter.import($0) }),
            Family(name: "xmeml", root: "xmeml", body: """
                <xmeml version="5"><sequence><name>s</name><rate><timebase>25</timebase></rate>
                <media><video><track><generatoritem id="Text 0"><start>0</start><end>50</end>
                <effect><effectid>Text</effectid><parameter><parameterid>str</parameterid>
                <value>&x;</value></parameter></effect></generatoritem></track></video></media>
                </sequence></xmeml>
                """, importer: { try PremiereImporter.import($0) }),
            Family(name: "DCP SMPTE", root: "SubtitleReel", body: """
                <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">
                <Id>urn:uuid:11111111-1111-1111-1111-111111111111</Id><EditRate>24 1</EditRate>
                <TimeCodeRate>24</TimeCodeRate><SubtitleList><Font>
                <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:02:00">
                <Text Vposition="10">&x;</Text></Subtitle></Font></SubtitleList></SubtitleReel>
                """, importer: { try DCPSMPTEImporter.import($0) }),
            Family(name: "DCP InterOp", root: "DCSubtitle", body: """
                <DCSubtitle Version="1.0"><SubtitleID>11111111-1111-1111-1111-111111111111</SubtitleID>
                <Font><Subtitle SpotNumber="1" TimeIn="00:00:01:000" TimeOut="00:00:02:000">
                <Text VPosition="10">&x;</Text></Subtitle></Font></DCSubtitle>
                """, importer: { try DCPInterOpImporter.import($0) }),
        ]
    }

    func testEveryXMLImporterRefusesAnExternalFileEntity() {
        for family in families {
            let data = withEntity(root: family.root, declarations: external, body: family.body)
            XCTAssertThrowsError(try family.importer(data), family.name) { error in
                XCTAssertTrue(error is UntrustedXML.Refusal, "\(family.name): \(error)")
            }
        }
    }

    func testEveryXMLImporterRefusesANestedEntityBomb() {
        for family in families {
            let data = withEntity(root: family.root, declarations: bomb, body: family.body)
            XCTAssertThrowsError(try family.importer(data), family.name) { error in
                XCTAssertEqual(error as? UntrustedXML.Refusal, .entityDeclaration, family.name)
            }
        }
    }

    /// The same documents without the DTD still import: the check refuses the
    /// declaration, not the format.
    func testTheSameDocumentsWithoutEntitiesStillImport() throws {
        for family in families {
            let body = family.body.replacingOccurrences(of: "&x;", with: "Hello")
            let tracks = try family.importer(Data(body.utf8))
            let text = tracks.flatMap(\.subtitles).map(\.plainText).joined()
            XCTAssertTrue(text.contains("Hello"), "\(family.name): \(text)")
        }
    }
}
