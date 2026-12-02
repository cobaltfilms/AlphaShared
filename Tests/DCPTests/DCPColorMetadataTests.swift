import XCTest
@testable import AlphaSubDCPRead

/// The colour signalling a DCP declares now travels with the composition:
/// parsed off the picture essence descriptor on import, carried in the project
/// file, and re-emitted on export. These tests cover the parsing table and the
/// serialisation, both of which are easy to break silently.
final class DCPColorMetadataTests: XCTestCase {

    /// Real asdcp-info output for a conformant 2K DCDM picture track, trimmed
    /// to the fields the parser reads.
    private let dcdmDescriptor = """
    SMPTE 429 file essence type is JPEG 2000 pictures, (29773 edit units).
                    EditRate = 24/1
      TransferCharacteristic = 060e2b34.04010108.04010101.01070000
             CodingEquations = 060e2b34.04010101.04010101.02020000
              ColorPrimaries = 060e2b34.0401010d.04010101.03050000
             ComponentMaxRef = 4095
             ComponentMinRef = 0
    """

    func testParsesDCDMSignalling() {
        let color = MXFProbe.parseColorMetadata(dcdmDescriptor)
        XCTAssertEqual(color.primaries, "SMPTE_428_1")
        XCTAssertEqual(color.transferCharacteristic, "SMPTE_428_1")
        XCTAssertEqual(color.codingEquations, "ITU_R_709_2")
        XCTAssertEqual(color.componentMaxRef, 4095)
        XCTAssertEqual(color.componentMinRef, 0)
        XCTAssertTrue(color.isDCDM)
        XCTAssertEqual(color.isFullRange(bitDepth: 12), true)
    }

    func testIgnoresTheULVersionByte() {
        // The eighth byte is the registry version and writers disagree on it
        // for the same value; keying on it would make the table miss.
        let older = dcdmDescriptor.replacingOccurrences(
            of: "060e2b34.0401010d.04010101.03050000",
            with: "060e2b34.04010106.04010101.03050000")
        XCTAssertEqual(MXFProbe.parseColorMetadata(older).primaries, "SMPTE_428_1")
    }

    func testPreservesAnUnrecognisedUL() {
        let exotic = dcdmDescriptor.replacingOccurrences(
            of: "060e2b34.0401010d.04010101.03050000",
            with: "060e2b34.0401010d.04010101.03ff0000")
        // Dropping it would lose information about a package we may re-emit.
        XCTAssertEqual(MXFProbe.parseColorMetadata(exotic).primaries,
                       "060e2b34.0401010d.04010101.03ff0000")
    }

    func testRecognisesHDRTransferCurves() {
        for (ul, name) in [("04010101010a0000", "SMPTE_ST_2084_PQ"),
                           ("04010101010b0000", "ITU_R_2100_HLG"),
                           ("0401010101020000", "ITU_R_709_2")] {
            let output = "  TransferCharacteristic = 060e2b34.0401010d.\(ul.prefix(8)).\(ul.suffix(8))"
            XCTAssertEqual(MXFProbe.parseColorMetadata(output).transferCharacteristic, name)
        }
    }

    func testNarrowRangeIsNotReportedAsFull() {
        var color = DCPColorMetadata()
        color.componentMinRef = 256
        color.componentMaxRef = 3760
        XCTAssertEqual(color.isFullRange(bitDepth: 12), false)
    }

    func testRangeIsUnknownWhenTheDescriptorIsSilent() {
        XCTAssertNil(DCPColorMetadata().isFullRange(bitDepth: 12))
    }

    func testAbsentSignallingIsEmpty() {
        XCTAssertTrue(MXFProbe.parseColorMetadata("no colour fields here").isEmpty)
        XCTAssertTrue(DCPColorMetadata().isEmpty)
        XCTAssertFalse(MXFProbe.parseColorMetadata(dcdmDescriptor).isEmpty)
    }

    func testSoundAssetsGetNoColorMetadata() throws {
        let sound = """
        SMPTE 429 file essence type is PCM audio, (29773 edit units).
                   EditRate = 24/1
          ContainerDuration = 29773
        """
        let result = try MXFProbe.parse(sound, fileURL: URL(fileURLWithPath: "/tmp/a.mxf"))
        XCTAssertEqual(result.kind, .sound)
        XCTAssertTrue(result.color.isEmpty)
    }

    func testPictureProbeCarriesColorIntoTheAssetRef() throws {
        let result = try MXFProbe.parse(dcdmDescriptor, fileURL: URL(fileURLWithPath: "/tmp/v.mxf"))
        XCTAssertEqual(result.kind, .picture)
        let ref = result.assetRef(filePath: "/tmp/v.mxf")
        XCTAssertEqual(ref.color?.primaries, "SMPTE_428_1")
    }

    // MARK: Serialisation

    func testColorMetadataRoundTripsThroughTheProjectFile() throws {
        var color = DCPColorMetadata(primaries: "SMPTE_428_1",
                                     transferCharacteristic: "SMPTE_428_1",
                                     codingEquations: "ITU_R_709_2",
                                     componentMinRef: 0, componentMaxRef: 4095)
        color.maxCLL = 1000
        color.maxFALL = 400
        var composition = DCPComposition(standard: .smpte, title: "T",
                                         contentKind: "feature", issuer: "me")
        composition.metadata.color = color

        let data = try JSONEncoder().encode(composition)
        let decoded = try JSONDecoder().decode(DCPComposition.self, from: data)
        XCTAssertEqual(decoded.metadata.color, color)
        XCTAssertEqual(decoded.metadata.color?.maxCLL, 1000)
    }

    func testProjectsSavedBeforeColorMetadataStillOpen() throws {
        // Optional on purpose: a non-optional field would throw keyNotFound on
        // every project written before this shipped.
        var composition = DCPComposition(standard: .smpte, title: "T",
                                         contentKind: "feature", issuer: "me")
        composition.metadata.color = DCPColorMetadata(primaries: "ITU_R_709_2")
        var object = try JSONSerialization.jsonObject(
            with: try JSONEncoder().encode(composition)) as? [String: Any] ?? [:]
        var metadata = object["metadata"] as? [String: Any] ?? [:]
        XCTAssertNotNil(metadata["color"], "the field must actually be persisted")
        metadata.removeValue(forKey: "color")
        object["metadata"] = metadata

        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(DCPComposition.self, from: legacy)
        XCTAssertNil(decoded.metadata.color)
    }
    // MARK: The registry itself

    /// The colour-primaries table was rotated by one for its first three
    /// entries, so a Rec. 709 source probed as SMPTE 170M and a 170M source
    /// probed as PAL. Every value below is cross-checked against two
    /// independent implementations that agree with each other — asdcplib's
    /// MDD table (CineCert, who wrote the DCP specs) and FFmpeg's
    /// `ff_mxf_color_primaries_uls` — rather than against our own reading of
    /// the registry.
    func testColorPrimariesRegistryMatchesTheReferenceImplementations() {
        let expected: [(String, String)] = [
            ("03010000", "SMPTE_170M"),
            ("03020000", "ITU_R_470_PAL"),
            ("03030000", "ITU_R_709_2"),
            ("03040000", "ITU_R_2020"),
            ("03050000", "SMPTE_428_1"),
            ("03060000", "P3_D65"),
        ]
        for (suffix, name) in expected {
            let descriptor = "          ColorPrimaries = 060e2b34.0401010d.04010101.\(suffix)"
            XCTAssertEqual(MXFProbe.parseColorMetadata(descriptor).primaries, name, suffix)
        }
    }

    /// SMPTE 240M sits at 02.03 and Rec. 2020 non-constant luminance at 02.06.
    /// They were the same entry, and 02.06 was absent.
    func testCodingEquationsRegistryMatchesTheReferenceImplementations() {
        let expected: [(String, String)] = [
            ("02010000", "ITU_R_601_4"),
            ("02020000", "ITU_R_709_2"),
            ("02030000", "SMPTE_240M"),
            ("02060000", "ITU_R_2020_NCL"),
        ]
        for (suffix, name) in expected {
            let descriptor = "          CodingEquations = 060e2b34.0401010d.04010101.\(suffix)"
            XCTAssertEqual(MXFProbe.parseColorMetadata(descriptor).codingEquations, name, suffix)
        }
    }

    /// Gamma 2.6 is what a P3 theatrical master declares, and the table had
    /// no entry for it — so an authored P3 track file read back as a raw UL.
    func testTransferCharacteristicCoversTheCinemaCurves() {
        let expected: [(String, String)] = [
            ("01020000", "ITU_R_709_2"),
            ("01070000", "SMPTE_428_1"),
            ("010c0000", "GAMMA_2_6"),
            ("010d0000", "sRGB"),
        ]
        for (suffix, name) in expected {
            let descriptor = "   TransferCharacteristic = 060e2b34.0401010d.04010101.\(suffix)"
            XCTAssertEqual(MXFProbe.parseColorMetadata(descriptor).transferCharacteristic, name, suffix)
        }
    }

}
