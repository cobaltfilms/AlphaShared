import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// Who a package says wrote it.
///
/// Packages authored by AlphaDCP identified themselves as `AlphaSub` in four
/// XML places, and the MXF Identification said `ProductName = "AlphaSub DCP"`
/// with `ProductVersion` frozen at the literal `"1.0"` — wrong on every build
/// ever shipped, and invisible because nothing in the app displays it. Only a
/// third-party tool dumping the MXF header ever sees it.
///
/// Under the xctest bundle there is no `CFBundleShortVersionString` and the
/// bundle id is not AlphaDCP's, so `DCPCreator.current` degrades to the bare
/// `"AlphaSub"`. Every assertion below is therefore written against
/// `DCPCreator` rather than a hardcoded string — that is what lets one test
/// body be true in the test bundle and in both shipped apps.
final class DCPCreatorTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-creator-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        registerAllFormats()

        // The test bundle carries no AlphaSubToolBinaries resources and there
        // is no system asdcp-info, so without this the Identification test
        // skips — and a skipped test is silence, not coverage. Same hook the
        // sound round-trip tests use.
        if MXFProbe.asdcpInfoOverride == nil {
            let repoTool = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
            if FileManager.default.isExecutableFile(atPath: repoTool.path) {
                MXFProbe.asdcpInfoOverride = repoTool.path
            }
        }
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    // MARK: Formatting

    func testProductAndVersionAreJoinedWithASpace() {
        XCTAssertEqual(DCPCreator.string(product: "AlphaDCP", version: "1.0.1"),
                       "AlphaDCP 1.0.1")
    }

    /// A missing or empty version degrades to the bare product — never
    /// "AlphaDCP " with a dangling space, which would ship into the XML.
    func testAbsentVersionDegradesToTheBareProduct() {
        XCTAssertEqual(DCPCreator.string(product: "AlphaDCP", version: nil), "AlphaDCP")
        XCTAssertEqual(DCPCreator.string(product: "AlphaSub", version: ""), "AlphaSub")
    }

    func testCurrentIsTheFormattedPair() {
        XCTAssertEqual(DCPCreator.current,
                       DCPCreator.string(product: DCPCreator.product,
                                         version: DCPCreator.version))
        XCTAssertFalse(DCPCreator.current.hasSuffix(" "), DCPCreator.current)
    }

    // MARK: The package

    private func writePackage() throws -> DCPPackageWriter.Result {
        var track = Track(name: "FR", language: LanguageCode("fr"))
        track.frameRate = .fps24
        track.subtitles = [
            Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                     endTime: Timecode.fromSeconds(4, frameRate: .fps24),
                     textBlocks: [TextBlock(plainText: "Creator")]),
        ]
        let request = DCPPackageWriter.Request(
            packageName: "Creator_TST_S_FR-XX_INT_20_2K_ALS_20260814_ALS_SMPTE_OV",
            contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Creator_FR",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "Creator",
                pictureWidth: 2048, pictureHeight: 858))
        return try DCPPackageWriter.write(request, into: dir)
    }

    /// All three package XMLs name the same creator. The ASSETMAP writes it in
    /// two different element orders (SMPTE vs InterOp), which is why the
    /// literal existed four times and why a partial fix was easy to ship.
    func testEveryPackageXMLCarriesTheCreator() throws {
        let result = try writePackage()
        let expected = "<Creator>\(DCPCreator.current)</Creator>"

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        for suffix in ["_CPL.xml", "_PKL.xml"] {
            let name = try XCTUnwrap(files.first { $0.hasSuffix(suffix) }, "no \(suffix)")
            let xml = try String(contentsOf: result.packageURL.appendingPathComponent(name),
                                 encoding: .utf8)
            XCTAssertTrue(xml.contains(expected), "\(name) is missing \(expected)")
        }
        let assetMap = try String(
            contentsOf: result.packageURL.appendingPathComponent("ASSETMAP.xml"),
            encoding: .utf8)
        XCTAssertTrue(assetMap.contains(expected), "ASSETMAP is missing \(expected)")
    }

    /// The CPL's `<Creator>` and the MXF's Identification describe one fact,
    /// and they are derived in two languages from two code paths — the exact
    /// shape that has produced repeated "the CPL says one thing, the essence
    /// says another" bugs here. So assert they agree rather than assuming it.
    ///
    /// `WriterInfo.ProductVersion` surfaces in an asdcp-info dump as
    /// `VersionString`; the `ProductVersion` line is a structured version
    /// asdcplib derives separately.
    func testMXFIdentificationMatchesTheCPLCreator() throws {
        let result = try writePackage()
        let mxfName = try XCTUnwrap(
            try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
                .first { $0.hasSuffix(".mxf") },
            "the SMPTE package must contain a subtitle MXF")
        let mxf = result.packageURL.appendingPathComponent(mxfName)

        guard let probe = try? MXFProbe.probe(url: mxf) else {
            throw XCTSkip("asdcp-info unavailable")
        }
        let dump = probe.rawOutput

        func field(_ name: String) -> String? {
            for line in dump.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1)
                guard parts.count == 2,
                      parts[0].trimmingCharacters(in: .whitespaces) == name else { continue }
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
            return nil
        }

        XCTAssertEqual(field("ProductName"), DCPCreator.product,
                       "MXF ProductName must match the product the CPL names")
        XCTAssertEqual(field("CompanyName"), DCPCreator.companyName)
        // Was hardcoded "1.0" on every build ever shipped.
        XCTAssertEqual(field("VersionString") ?? "", DCPCreator.version ?? "",
                       "MXF version must come from the bundle, never a literal")
        XCTAssertNotEqual(field("ProductName"), "AlphaSub DCP",
                          "the old hardcoded product name is gone")
    }
}
