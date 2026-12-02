import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - RDD 52 §8.6.4, the CPL's mirror of the MXF's MCA labels
//
// The sound file now carries MCA sub-descriptors, and §8.6.4 requires the CPL
// to carry their ST 2001-1 XML in an `MCASubDescriptors` element. easyDCP
// checks both halves separately: labelling the MXF alone still fails with
// "MCA Sub Descriptors missing for CPL".
//
// The schema in RDD 52 §8.6.4 is the authority for the namespaces below; it
// was read from the published PDF rather than inferred.

final class MCASubDescriptorMirrorTests: XCTestCase {

    private let sampleInner = """
                      <r0:SoundfieldGroupLabelSubDescriptor>
                        <r1:MCATagSymbol>sg51</r1:MCATagSymbol>
                      </r0:SoundfieldGroupLabelSubDescriptor>

    """

    /// Two registries. The sub-descriptor ELEMENTS are 395/AAF; their
    /// PROPERTIES are 335. RDD 52's schema only declares the elements, so the
    /// split is invisible there — it came from diffing an easyDCP-produced
    /// Bv2.1 package that passes validation.
    func testTheElementUsesBothRegistryNamespaces() {
        let xml = DCPPackageWriter.mcaSubDescriptorsElement(sampleInner)
        XCTAssertTrue(xml.contains("<mca:MCASubDescriptors"))
        XCTAssertTrue(xml.contains("xmlns:mca=\"http://isdcf.com/ns/cplmd/mca\""))
        XCTAssertTrue(xml.contains("xmlns:r0=\"http://www.smpte-ra.org/reg/395/2014/13/1/aaf\""))
        XCTAssertTrue(xml.contains("xmlns:r1=\"http://www.smpte-ra.org/reg/335/2012\""))
        XCTAssertTrue(xml.contains("</mca:MCASubDescriptors>"))
    }

    /// Nothing to mirror means no element. An empty `MCASubDescriptors`
    /// satisfies the schema's `minOccurs="0"` but claims a labelling the file
    /// does not have, which is the failure this whole exercise is about.
    func testNoLabelsProducesNoElement() {
        XCTAssertEqual(DCPPackageWriter.mcaSubDescriptorsElement(nil), "")
        XCTAssertEqual(DCPPackageWriter.mcaSubDescriptorsElement(""), "")
    }

    func testTheFragmentIsCarriedThroughVerbatim() {
        let xml = DCPPackageWriter.mcaSubDescriptorsElement(sampleInner)
        XCTAssertTrue(xml.contains("<r1:MCATagSymbol>sg51</r1:MCATagSymbol>"),
                      "the mirror must reproduce the MXF's own values, not a re-derivation")
    }

    /// It has to land inside the CompositionMetadataAsset — that is the
    /// `xs:any` extension point §8.6.4 names, and a validator looks there.
    func testItLandsInsideTheCompositionMetadataAsset() throws {
        var picture = DCPAssetRef(uuid: UUID(), kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        let composition = DCPComposition(uuid: UUID(), standard: .smpte, title: "T",
                                         reels: [DCPReel(picture: picture)])
        var r = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte, sourceComposition: composition,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858))
        r.mediaMode = .reference
        r.profile = .smpteBv21

        let cpl = DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                            subtitleRefs: [nil],
                                            mcaSubDescriptorXML: sampleInner)

        guard let metaOpen = cpl.range(of: "<meta:CompositionMetadataAsset"),
              let metaClose = cpl.range(of: "</meta:CompositionMetadataAsset>"),
              let mca = cpl.range(of: "<mca:MCASubDescriptors")
        else { return XCTFail("expected the metadata asset and the mirror") }

        XCTAssertTrue(metaOpen.upperBound < mca.lowerBound && mca.upperBound < metaClose.lowerBound,
                      "MCASubDescriptors must sit inside the CompositionMetadataAsset")
    }

    /// The written CPL still validates against ST 429-7 with the mirror in it:
    /// the extension point is `xs:any`, but a malformed fragment would break
    /// the whole document.
    func testTheCPLStaysSchemaValidWithTheMirror() throws {
        let schema = ["/Library/Frameworks/Python.framework/Versions/3.12/lib/python3.12/site-packages/clairmeta/xsd",
                      "/opt/homebrew/lib/python3.12/site-packages/clairmeta/xsd"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("SMPTE-429-7-2006-CPL.xsd") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let schema else { throw XCTSkip("ClairMeta's schemas are not installed") }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint not available")
        }

        var picture = DCPAssetRef(uuid: UUID(), kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        let composition = DCPComposition(uuid: UUID(), standard: .smpte, title: "T",
                                         reels: [DCPReel(picture: picture)])
        var r = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte, sourceComposition: composition,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858))
        r.mediaMode = .reference
        r.profile = .smpteBv21
        let cpl = DCPPackageWriter.buildCPL(request: r, cplName: "C", cplUUID: UUID(),
                                            subtitleRefs: [nil],
                                            mcaSubDescriptorXML: sampleInner)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mca-\(UUID().uuidString).xml")
        try cpl.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--noout", "--schema", schema.path, url.path]
        let errors = Pipe(); process.standardError = errors; process.standardOutput = Pipe()
        try process.run()
        let output = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? ""
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "CPL not schema-valid:\n\(output)")
    }
}

// MARK: - The mirror has to be COMPLETE, not merely present
//
// §8.6.4 asks the CPL to mirror the track file, and easyDCP enforces it
// property by property: it reads MCATitle from the MXF, looks for it in the
// CPL node, and reports the absence as
// "Value '' of element '' not expected value 'Audio Title'" — a message that
// names neither the element nor the file, and reads like a value mismatch
// rather than the omission it is.
//
// A serialiser that emits a SUBSET passes every test that only checks the
// element is there. Two rewrapped deliveries went out that way: the MXF kept
// MCATitle/MCATitleVersion/MCAAudioContentKind/MCAAudioElementKind (Clone
// copies every property) while the CPL mirror silently dropped all four.

final class MCAMirrorCompletenessTests: XCTestCase {

    /// asdcplib's config parser only ever sets four properties, so no sound
    /// file this app can author would exercise the rest. The bridge builds a
    /// fully-populated pair for exactly this test.
    private func mirror() throws -> String {
        try SMPTEMXFWriter.mcaMirrorOfPopulatedDescriptors()
    }

    /// Every ST 377-4 property the MXF can carry must come back out. Before
    /// the fix this failed on eight of the thirteen.
    func testEveryPropertyPresentInTheFileReachesTheCPL() throws {
        let xml = try mirror()
        for property in ["InstanceID", "MCALabelDictionaryID", "MCALinkID",
                         "MCATagSymbol", "MCATagName", "MCAChannelID",
                         "RFC5646SpokenLanguage",
                         "MCATitle", "MCATitleVersion", "MCATitleSubVersion",
                         "MCAEpisode", "MCAPartitionKind", "MCAPartitionNumber",
                         "MCAAudioContentKind", "MCAAudioElementKind",
                         "SoundfieldGroupLinkID"] {
            XCTAssertTrue(xml.contains("<r1:\(property)>"),
                          "the §8.6.4 mirror drops \(property) — easyDCP reads it from the "
                          + "MXF and reports the gap as a value mismatch\n\(xml)")
        }
    }

    /// Each property carries the file's own value. The hook sets each one to
    /// its own name, so a serialiser that wrote the right element with the
    /// wrong source (MCATitleVersion holding MCATitle's text, say) is caught.
    func testEachPropertyCarriesItsOwnValue() throws {
        let xml = try mirror()
        for property in ["MCATitle", "MCATitleVersion", "MCATitleSubVersion",
                         "MCAEpisode", "MCAPartitionKind", "MCAPartitionNumber",
                         "MCAAudioContentKind", "MCAAudioElementKind"] {
            XCTAssertTrue(xml.contains("<r1:\(property)>\(property)</r1:\(property)>"),
                          "\(property) is mirrored from the wrong property\n\(xml)")
        }
    }

    /// Prefix matching is not enough: `contains("<r1:MCATitle>")` is satisfied
    /// by `MCATitleVersion` in a serialiser that forgot the closing bracket, so
    /// pin the one pair that can shadow the other.
    func testMCATitleAndItsVersionAreDistinctElements() throws {
        let xml = try mirror()
        XCTAssertTrue(xml.contains("<r1:MCATitle>MCATitle</r1:MCATitle>"))
        XCTAssertTrue(xml.contains("<r1:MCATitleVersion>MCATitleVersion</r1:MCATitleVersion>"))
    }

    /// Element order inside a sub-descriptor follows the 335 registry, the
    /// order an easyDCP-authored package that passes validation uses:
    /// the descriptive properties after the spoken language, and the channel's
    /// SoundfieldGroupLinkID after everything it inherits.
    func testTheOrderMatchesAValidatedPackage() throws {
        let xml = try mirror()
        func offset(_ needle: String) throws -> String.Index {
            try XCTUnwrap(xml.range(of: needle)?.lowerBound, "missing \(needle)")
        }
        let language = try offset("<r1:RFC5646SpokenLanguage>")
        let title = try offset("<r1:MCATitle>")
        let elementKind = try offset("<r1:MCAAudioElementKind>")
        let link = try offset("<r1:SoundfieldGroupLinkID>")
        XCTAssertLessThan(language, title, "MCATitle follows the spoken language")
        XCTAssertLessThan(title, elementKind, "registry order within the descriptive block")
        XCTAssertLessThan(elementKind, link,
                          "a channel's SoundfieldGroupLinkID comes after the inherited properties")
    }

    /// Both element kinds still come out, each in the AAF (395) namespace with
    /// its properties in 335 — the split the mirror got right from the start.
    func testBothSubDescriptorKindsAreEmitted() throws {
        let xml = try mirror()
        XCTAssertTrue(xml.contains("<r0:SoundfieldGroupLabelSubDescriptor>"))
        XCTAssertTrue(xml.contains("<r0:AudioChannelLabelSubDescriptor>"))
    }

    /// Wrapped in the CPL element, the completed mirror is still a well-formed
    /// fragment — a dropped closing tag would take the whole CPL down.
    func testTheCompletedMirrorParses() throws {
        let element = DCPPackageWriter.mcaSubDescriptorsElement(try mirror())
        XCTAssertNoThrow(try XMLDocument(xmlString: element, options: []),
                         "the mirror must be parseable inside the CompositionMetadataAsset")
    }
}
