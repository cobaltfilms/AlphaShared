import XCTest
@testable import AlphaSubDCPRead

/// The key file is now written as an XML key digest rather than our own JSON.
///
/// Two properties matter and they pull in opposite directions. What we WRITE is
/// strict: our namespace, our root element, byte-stable so it can be diffed.
/// What we READ is liberal: the parser matches on local names, so a Fraunhofer
/// digest from easyDCP opens here unchanged, and so does anything else that
/// adopts the shape.
///
/// Round-tripping is the sharp edge. A document we emit has to come back
/// through our own parser identical — otherwise the failure mode is a key file
/// only we can read, which is exactly what the JSON was.
/// ⚠️ EVERY key and UUID in this file is fabricated, and must stay that way.
/// A digest holds live AES content keys; a fixture copied from a real package
/// puts a client's film one `git clone` away from being decryptable. The
/// values below are deliberately patterned (all-1s, all-2s) so that a real one
/// pasted in among them is obvious on sight.
final class DCPKeyDigestTests: XCTestCase {

    // A two-reel, three-asset-per-reel composition — the shape a real feature
    // digest has, and the one that catches reel grouping.
    private let cplID = UUID()
    private let reel1 = UUID()
    private let reel2 = UUID()

    private func sampleBundle() -> DCPKeyBundle {
        func key(_ type: String, _ hex: String, reel: UUID, annotation: String) -> DCPKeyBundle.Key {
            DCPKeyBundle.Key(keyType: type, keyID: UUID(), keyHex: hex,
                             cplID: cplID, assetID: UUID(),
                             reelID: reel, annotationText: annotation,
                             cplName: "ExampleFilm_FTR-1_F-185_EN-XX_51_2K_20260101_SMPTE_OV")
        }
        return DCPKeyBundle(
            packageName: "ExampleFilm_OV",
            contentTitle: "ExampleFilm",
            createdISO8601: "2026-08-25T12:00:00+00:00",
            keys: [
                key("MDIK", "00000000000000000000000000000000", reel: reel1, annotation: "bob0A"),
                key("MDAK", "11111111111111111111111111111111", reel: reel1, annotation: "bob0A"),
                key("MDSK", "22222222222222222222222222222222", reel: reel1, annotation: "Silence for: bob0A"),
                key("MDIK", "33333333333333333333333333333333", reel: reel2, annotation: "reel2 picture"),
                key("MDAK", "44444444444444444444444444444444", reel: reel2, annotation: "6x channel audio"),
                key("MDSK", "55555555555555555555555555555555", reel: reel2, annotation: "ExampleFilm_EN"),
            ],
            isInterop: false)
    }

    // MARK: Round trip

    func testDigestRoundTripsEveryKey() throws {
        let original = sampleBundle()
        let xml = original.dcpDigXML()
        let parsed = try DCPKeyBundle.fromDCPDig(data: Data(xml.utf8), fallbackName: "ExampleFilm_OV")

        XCTAssertEqual(parsed.keys.count, original.keys.count)
        for key in original.keys {
            let aes = parsed.aesKey(forKeyID: key.keyID)
            XCTAssertNotNil(aes, "key \(key.keyID) did not survive the round trip")
            XCTAssertEqual(aes?.count, 16)
        }
    }

    /// The reel each key sits on has to come back, or a second write would
    /// flatten a multi-reel feature into one reel and slowly lose the structure
    /// every time the file is touched.
    func testDigestRoundTripsReelGrouping() throws {
        let xml = sampleBundle().dcpDigXML()
        let parsed = try DCPKeyBundle.fromDCPDig(data: Data(xml.utf8), fallbackName: "x")

        let reels = Set(parsed.keys.compactMap(\.reelID))
        XCTAssertEqual(reels.count, 2, "two reels in, two reels out")
        XCTAssertTrue(reels.contains("urn:uuid:\(reel1.uuidString.lowercased())"))
        XCTAssertTrue(reels.contains("urn:uuid:\(reel2.uuidString.lowercased())"))

        // …and each reel still carries its own three assets.
        for reel in reels {
            XCTAssertEqual(parsed.keys.filter { $0.reelID == reel }.count, 3)
        }
    }

    func testDigestRoundTripsAnnotationsAndCompositionName() throws {
        let xml = sampleBundle().dcpDigXML()
        let parsed = try DCPKeyBundle.fromDCPDig(data: Data(xml.utf8), fallbackName: "x")

        XCTAssertTrue(parsed.keys.allSatisfy { $0.cplName?.hasPrefix("ExampleFilm_FTR-1") == true })
        XCTAssertTrue(parsed.keys.contains { $0.annotationText == "Silence for: bob0A" })
        XCTAssertEqual(parsed.isInterop, false)
    }

    /// Writing the same bundle twice must produce identical bytes, so a digest
    /// can be diffed and a re-export doesn't look like a change.
    func testDigestWriteIsStable() {
        let bundle = sampleBundle()
        XCTAssertEqual(bundle.dcpDigXML(), bundle.dcpDigXML())
    }

    // MARK: Shape

    func testDigestHasTheExpectedEnvelope() {
        let xml = sampleBundle().dcpDigXML()
        XCTAssertTrue(xml.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        XCTAssertTrue(xml.contains("<DCPKeyDigest"))
        XCTAssertTrue(xml.contains(DCPKeyBundle.digestNamespace))
        XCTAssertTrue(xml.contains("<Conformity>SMPTE</Conformity>"))
        XCTAssertTrue(xml.contains("<InteropMode>false</InteropMode>"))
        // Assets in CPL order within a reel.
        let firstReel = xml.components(separatedBy: "<Reel>")[1]
        let picture = firstReel.range(of: "<MainPicture>")
        let sound = firstReel.range(of: "<MainSound>")
        let subtitle = firstReel.range(of: "<MainSubtitle>")
        XCTAssertNotNil(picture); XCTAssertNotNil(sound); XCTAssertNotNil(subtitle)
        if let p = picture, let s = sound, let t = subtitle {
            XCTAssertTrue(p.lowerBound < s.lowerBound)
            XCTAssertTrue(s.lowerBound < t.lowerBound)
        }
    }

    func testInteropPackageIsDeclaredInterop() {
        var bundle = sampleBundle()
        bundle.isInterop = true
        let xml = bundle.dcpDigXML()
        XCTAssertTrue(xml.contains("<Conformity>INTEROP</Conformity>"))
        XCTAssertTrue(xml.contains("<InteropMode>true</InteropMode>"))
    }

    /// Text that would break the document if it were pasted in raw. A DCP
    /// annotation is free text and routinely contains an ampersand.
    func testAnnotationsAreEscaped() throws {
        var bundle = sampleBundle()
        bundle.keys[0].annotationText = "R&D <test> \"quoted\""
        let xml = bundle.dcpDigXML()
        XCTAssertTrue(xml.contains("R&amp;D &lt;test&gt;"))
        let parsed = try DCPKeyBundle.fromDCPDig(data: Data(xml.utf8), fallbackName: "x")
        XCTAssertTrue(parsed.keys.contains { $0.annotationText == "R&D <test> \"quoted\"" })
    }

    // MARK: Back-compatibility

    /// Every keystore on every machine is full of `.keys.json`, and those
    /// packages must stay openable. `loadAny` picks the parser by content.
    func testLegacyJSONBundleStillLoads() throws {
        let bundle = sampleBundle()
        let encoder = JSONEncoder()
        let data = try encoder.encode(bundle)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Legacy.keys.json")
        try data.write(to: url)

        let loaded = try DCPKeyBundle.loadAny(from: url)
        XCTAssertEqual(loaded.keys.count, bundle.keys.count)
        XCTAssertNotNil(loaded.aesKey(forKeyID: bundle.keys[0].keyID))
    }

    /// A JSON bundle written before reel ids existed has none. It must still
    /// produce a valid digest — the keys are what unlock the package.
    func testBundleWithoutReelIDsStillWritesAValidDigest() throws {
        let keys = sampleBundle().keys.map { key -> DCPKeyBundle.Key in
            var k = key
            k.reelID = nil
            k.annotationText = nil
            return k
        }
        let bundle = DCPKeyBundle(packageName: "Old", contentTitle: "Old",
                                  createdISO8601: "", keys: keys)
        let parsed = try DCPKeyBundle.fromDCPDig(data: Data(bundle.dcpDigXML().utf8),
                                                 fallbackName: "Old")
        XCTAssertEqual(parsed.keys.count, keys.count)
        for key in keys {
            XCTAssertNotNil(parsed.aesKey(forKeyID: key.keyID))
        }
    }

    // MARK: Reading other people's digests

    /// A Fraunhofer/easyDCP digest, verbatim. Reading these is the half of
    /// interoperability we keep: our own namespace on the way out does not
    /// change what we accept on the way in, and an operator handed a .dcpdig by
    /// a lab must be able to unlock the package with it.
    private static let fraunhoferSample = """
    <?xml version="1.0" encoding="UTF-8"?>
    <FHG_DCP_DIGEST xmlns="http://www.fhg.de/2009/04/02/dcpdig">
        <Version>2</Version>
        <Conformity>SMPTE</Conformity>
        <InteropMode>false</InteropMode>
        <CompositionList>
            <Composition>
                <Id>urn:uuid:11111111-1111-1111-1111-111111111111</Id>
                <AnnotationText>ExampleFilm_FTR-1_F-185_EN-XX_51_2K_20260101_SMPTE_OV</AnnotationText>
                <ContentTitleText>ExampleFilm_FTR-1_F-185_EN-XX_51_2K_20260101_SMPTE_OV</ContentTitleText>
                <ReelList>
                    <Reel>
                        <Id>urn:uuid:22222222-2222-2222-2222-222222222222</Id>
                        <MainPicture>
                            <Id>urn:uuid:33333333-3333-3333-3333-333333333333</Id>
                            <AnnotationText>bob0A</AnnotationText>
                            <KeyId>urn:uuid:44444444-4444-4444-4444-444444444444</KeyId>
                            <Key>00000000000000000000000000000000</Key>
                        </MainPicture>
                        <MainSound>
                            <Id>urn:uuid:55555555-5555-5555-5555-555555555555</Id>
                            <AnnotationText>bob0A</AnnotationText>
                            <KeyId>urn:uuid:66666666-6666-6666-6666-666666666666</KeyId>
                            <Key>11111111111111111111111111111111</Key>
                        </MainSound>
                        <MainSubtitle>
                            <Id>urn:uuid:77777777-7777-7777-7777-777777777777</Id>
                            <AnnotationText>Silence for: bob0A</AnnotationText>
                            <KeyId>urn:uuid:88888888-8888-8888-8888-888888888888</KeyId>
                            <Key>22222222222222222222222222222222</Key>
                        </MainSubtitle>
                    </Reel>
                    <Reel>
                        <Id>urn:uuid:99999999-9999-9999-9999-999999999999</Id>
                        <MainPicture>
                            <Id>urn:uuid:aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa</Id>
                            <AnnotationText>reel2 picture</AnnotationText>
                            <KeyId>urn:uuid:bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb</KeyId>
                            <Key>33333333333333333333333333333333</Key>
                        </MainPicture>
                        <MainSound>
                            <Id>urn:uuid:cccccccc-cccc-cccc-cccc-cccccccccccc</Id>
                            <AnnotationText>6x channel audio</AnnotationText>
                            <KeyId>urn:uuid:dddddddd-dddd-dddd-dddd-dddddddddddd</KeyId>
                            <Key>44444444444444444444444444444444</Key>
                        </MainSound>
                        <MainSubtitle>
                            <Id>urn:uuid:eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee</Id>
                            <AnnotationText>ExampleFilm_EN</AnnotationText>
                            <KeyId>urn:uuid:ffffffff-ffff-ffff-ffff-ffffffffffff</KeyId>
                            <Key>55555555555555555555555555555555</Key>
                        </MainSubtitle>
                    </Reel>
                </ReelList>
            </Composition>
        </CompositionList>
    </FHG_DCP_DIGEST>
    """

    func testReadsAFraunhoferDigest() throws {
        let bundle = try DCPKeyBundle.fromDCPDig(
            data: Data(Self.fraunhoferSample.utf8), fallbackName: "ExampleFilm")

        XCTAssertEqual(bundle.keys.count, 6)
        XCTAssertEqual(bundle.isInterop, false)
        XCTAssertEqual(bundle.contentTitle,
                       "ExampleFilm_FTR-1_F-185_EN-XX_51_2K_20260101_SMPTE_OV")

        // A key from each reel, resolved the way the extractor resolves them.
        XCTAssertEqual(bundle.aesKey(forKeyID: "urn:uuid:44444444-4444-4444-4444-444444444444")?
                        .map { String(format: "%02x", $0) }.joined(),
                       "00000000000000000000000000000000")
        XCTAssertEqual(bundle.aesKey(forKeyID: "ffffffff-ffff-ffff-ffff-ffffffffffff")?
                        .map { String(format: "%02x", $0) }.joined(),
                       "55555555555555555555555555555555")
    }

    /// Reel grouping survives the import, so re-writing someone else's digest
    /// in our namespace preserves its structure rather than flattening it.
    func testFraunhoferDigestKeepsItsTwoReels() throws {
        let bundle = try DCPKeyBundle.fromDCPDig(
            data: Data(Self.fraunhoferSample.utf8), fallbackName: "ExampleFilm")
        let reels = Set(bundle.keys.compactMap(\.reelID))
        XCTAssertEqual(reels, [
            "urn:uuid:22222222-2222-2222-2222-222222222222",
            "urn:uuid:99999999-9999-9999-9999-999999999999",
        ])

        // …and re-emitting it in our namespace loses nothing.
        let reparsed = try DCPKeyBundle.fromDCPDig(data: Data(bundle.dcpDigXML().utf8),
                                                   fallbackName: "x")
        XCTAssertEqual(reparsed.keys.count, 6)
        XCTAssertEqual(Set(reparsed.keys.compactMap(\.reelID)), reels)
    }

    // MARK: The easyDCP-compatible export

    /// A copy in Fraunhofer's namespace, so a package AlphaDCP encrypted can be
    /// opened by easyDCP. Three lines differ — root element, namespace, version
    /// — and nothing else, which is the whole reason the format was built to
    /// the same shape.
    func testEasyDCPFlavourDiffersInExactlyThreeLines() {
        let bundle = sampleBundle()
        let native = bundle.dcpDigXML().components(separatedBy: "\n")
        let compat = bundle.dcpDigXML(flavour: .easyDCPCompatible).components(separatedBy: "\n")

        XCTAssertEqual(native.count, compat.count, "the documents must be the same shape")
        let differing = zip(native, compat).enumerated().filter { $0.element.0 != $0.element.1 }
        XCTAssertEqual(differing.count, 3,
                       "expected only root/namespace/version to differ, got: "
                       + differing.map(\.element.1).joined(separator: " | "))
    }

    func testEasyDCPFlavourUsesTheFraunhoferEnvelope() {
        let xml = sampleBundle().dcpDigXML(flavour: .easyDCPCompatible)
        XCTAssertTrue(xml.contains("<FHG_DCP_DIGEST xmlns=\"http://www.fhg.de/2009/04/02/dcpdig\">"))
        XCTAssertTrue(xml.contains("</FHG_DCP_DIGEST>"))
        // Every digest seen in the wild says 2, and how easyDCP treats a 1 is
        // not something we know.
        XCTAssertTrue(xml.contains("<Version>2</Version>"))
        XCTAssertFalse(xml.contains("DCPKeyDigest"))
        XCTAssertFalse(xml.contains(DCPKeyBundle.digestNamespace))
    }

    /// Writing is where the two formats are told apart, and the DEFAULT must
    /// stay ours: the file beside a package is the one whose specification we
    /// publish, and the other is only ever produced on request.
    func testNativeIsTheDefaultFlavour() {
        let bundle = sampleBundle()
        XCTAssertEqual(bundle.dcpDigXML(), bundle.dcpDigXML(flavour: .native))
        XCTAssertTrue(bundle.dcpDigXML().contains("<DCPKeyDigest"))
    }

    /// And it is the same keys — a converter that lost or altered one would be
    /// worse than no converter, because the failure is silent until a cinema
    /// cannot play the DCP.
    func testEasyDCPFlavourCarriesEveryKeyUnchanged() throws {
        let original = sampleBundle()
        let compat = try DCPKeyBundle.fromDCPDig(
            data: Data(original.dcpDigXML(flavour: .easyDCPCompatible).utf8),
            fallbackName: "x")

        XCTAssertEqual(compat.keys.count, original.keys.count)
        for key in original.keys {
            XCTAssertEqual(compat.aesKey(forKeyID: key.keyID),
                           original.aesKey(forKeyID: key.keyID),
                           "key \(key.keyID) changed in the conversion")
        }
        XCTAssertEqual(Set(compat.keys.compactMap(\.reelID)).count, 2,
                       "reel structure survives the conversion too")
    }
}
