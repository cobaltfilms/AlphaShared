import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// MXFProbe wraps the bundled asdcp-info CLI. These tests exercise the parser
/// against captured asdcp-info output (no external binary needed) and run the
/// full probe against the sample encrypted subtitle MXF (requires the bundled
/// asdcp-info, which ships in the app resources but may not be on the SPM
/// test PATH).
final class MXFProbeTests: XCTestCase {

    // MARK: - Parser unit tests (captured output)

    /// Captured from `asdcp-info -i -H -d encrypted_dcp/encrypted_sub.mxf` (a
    /// private sample). Truncated to the lines the parser cares about; the
    /// context, key and asset IDs were replaced with generated UUIDs.
    private let encryptedSubMXFOutput = """
    SMPTE 429 file essence type is Timed Text, (29773 edit units).
           ProductUUID: 7d836e16-37c7-4c22-b2e0-46a717e84f42
        ProductVersion: 4.3.4
           CompanyName: Fraunhofer IIS
           ProductName: easyDCP Creator+
      EncryptedEssence: Yes
                  HMAC: Yes
             ContextID: 9d1dda4e-2c00-4c89-aaeb-7b6edcbc43ac
    CryptographicKeyID: 8b0ff87b-5c9d-48e5-8bdf-3e74e376aa5d
             AssetUUID: bcec5879-d99c-41f9-bd0f-a2ee1d19f38c
        Label Set Type: SMPTE
                EditRate = 24/1
               ContainerDuration = 29773
    RFC5646LanguageTagList: fr
    """

    func testParsesEncryptedSubtitleMXF() throws {
        let result = try MXFProbe.parse(encryptedSubMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/x.mxf"))
        XCTAssertEqual(result.kind, .subtitle)
        XCTAssertEqual(result.standard, .smpte)
        XCTAssertEqual(result.editRateNum, 24)
        XCTAssertEqual(result.editRateDen, 1)
        XCTAssertEqual(result.durationEditUnits, 29773)
        XCTAssertEqual(result.assetUUID,
                       UUID(uuidString: "bcec5879-d99c-41f9-bd0f-a2ee1d19f38c"))
        XCTAssertTrue(result.isEncrypted)
        XCTAssertEqual(result.keyID,
                       UUID(uuidString: "8b0ff87b-5c9d-48e5-8bdf-3e74e376aa5d"))
        XCTAssertEqual(result.language, "fr")
        XCTAssertFalse(result.isStereoscopic)
        XCTAssertEqual(result.essenceTypeLabel, "Timed Text")
    }

    func testBuildsAssetRefFromProbeResult() throws {
        let result = try MXFProbe.parse(encryptedSubMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/x.mxf"))
        let ref = result.assetRef(filePath: "/path/to/sub.mxf")
        XCTAssertEqual(ref.kind, .subtitle)
        XCTAssertEqual(ref.editRateNum, 24)
        XCTAssertEqual(ref.duration, 29773)
        XCTAssertEqual(ref.language, "fr")
        XCTAssertEqual(ref.filePath, "/path/to/sub.mxf")
        XCTAssertEqual(ref.keyID, result.keyID)
        XCTAssertEqual(ref.uuid, result.assetUUID)
    }

    private let plaintextPictureMXFOutput = """
    SMPTE 429 file essence type is JPEG 2000 pictures, (172800 edit units).
             AssetUUID: d022999d-afe6-4f29-8de7-dd82dc3819af
        Label Set Type: SMPTE
                EditRate = 24/1
               ContainerDuration = 172800
    """

    func testClassifiesJPEG2000AsPicture() throws {
        let result = try MXFProbe.parse(plaintextPictureMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/pic.mxf"))
        XCTAssertEqual(result.kind, .picture)
        XCTAssertFalse(result.isEncrypted)
        XCTAssertEqual(result.essenceTypeLabel, "JPEG 2000 pictures")
        XCTAssertEqual(result.durationEditUnits, 172800)
    }

    // MARK: A warning ahead of the essence line
    //
    // DaVinci Resolve 21.2.1 writes a UL asdcp-info's dictionary lacks
    // (060e2b34.0101010e.04040503), and asdcp-info warns about it on stderr
    // before stdout's first line arrives. Every track file it wrote was
    // refused as "not an AS-DCP MXF" when imported on its own.

    private let unknownULWarning = "UL Dictionary: unknown UL: 060e2b34.0101010e.04040503.00000000"

    func testAWarningBeforeTheEssenceLineIsNotAVerdict() throws {
        let result = try MXFProbe.parse(unknownULWarning + "\n" + plaintextPictureMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/pic.mxf"))
        XCTAssertEqual(result.kind, .picture)
        XCTAssertEqual(result.durationEditUnits, 172800)
        XCTAssertEqual(result.editRateNum, 24)
    }

    func testTheProbeReadsStdoutApartFromStderr() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MXFProbeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A stand-in asdcp-info: the warning on stderr first, then the dump.
        let tool = dir.appendingPathComponent("asdcp-info")
        try """
        #!/bin/sh
        echo '\(unknownULWarning)' >&2
        cat <<'EOF'
        \(plaintextPictureMXFOutput)
        EOF
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let mxf = dir.appendingPathComponent("pic.mxf")
        try Data([0x06, 0x0e, 0x2b, 0x34]).write(to: mxf)

        let saved = MXFProbe.asdcpInfoOverride
        MXFProbe.asdcpInfoOverride = tool.path
        defer { MXFProbe.asdcpInfoOverride = saved }
        let result = try MXFProbe.probe(url: mxf)
        XCTAssertEqual(result.kind, .picture)
        XCTAssertFalse(result.rawOutput.contains("UL Dictionary"))
    }

    func testAFileTheToolCannotOpenIsStillRefused() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MXFProbeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("asdcp-info")
        try """
        #!/bin/sh
        echo 'Unexpected UL preamble: 3c.3f.78.6d' >&2
        echo 'Program stopped on error.' >&2
        exit 1
        """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let xml = dir.appendingPathComponent("not.mxf")
        try Data("<?xml".utf8).write(to: xml)

        let saved = MXFProbe.asdcpInfoOverride
        MXFProbe.asdcpInfoOverride = tool.path
        defer { MXFProbe.asdcpInfoOverride = saved }
        XCTAssertThrowsError(try MXFProbe.probe(url: xml)) { error in
            guard case MXFProbe.ProbeError.notMXF = error else {
                return XCTFail("expected notMXF, got \(error)")
            }
        }
    }

    // MARK: Picture geometry (ST 429-7 MainPicture requires it)
    //
    // Captured from the DaVinci Resolve 21 picture track file that produced an
    // invalid CPL: replacing a reel's picture with a loose MXF wrote a
    // MainPicture with no FrameRate and no ScreenAspectRatio, because the
    // probe never read either. Both are in the descriptor, twice — once in the
    // -H header dump ("AspectRatio = 2048/858") and once in the -d summary
    // ("AspectRatio: 2048/858") — and the key-name table above them mentions
    // the same words, which must NOT be mistaken for values.

    private let resolvePictureMXFOutput = """
    SMPTE 429 file essence type is JPEG 2000 pictures, (121000 edit units).
      30 01: 060e2b34.01010101.04060101.00000000 FileDescriptor_SampleRate
      32 02: 060e2b34.01010101.04010502.01000000 GenericPictureEssenceDescriptor_StoredHeight
      32 0e: 060e2b34.01010101.04010101.01000000 GenericPictureEssenceDescriptor_AspectRatio
                    EditRate = 24/1
                  SampleRate = 24/1
           ContainerDuration = 121000
                 StoredWidth = 2048
                StoredHeight = 858
                 AspectRatio = 2048/858
             AssetUUID: 7a149454-6872-428a-9f5e-07914c39f0a9
        Label Set Type: SMPTE
    """

    func testReadsPictureGeometryInCPLNotation() throws {
        let result = try MXFProbe.parse(resolvePictureMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/reel2.mxf"))
        // asdcp-info prints "2048/858"; ST 429-7 writes "2048 858".
        XCTAssertEqual(result.aspectRaw, "2048 858")
        XCTAssertEqual(result.frameRateRaw, "24 1")
        XCTAssertEqual(result.storedWidth, 2048)
        XCTAssertEqual(result.storedHeight, 858)
    }

    /// …and they reach the ref, which is what the CPL is written from.
    func testTheRefCarriesTheGeometry() throws {
        let ref = try MXFProbe.parse(resolvePictureMXFOutput,
                                     fileURL: URL(fileURLWithPath: "/reel2.mxf"))
            .assetRef(filePath: "/reel2.mxf")
        XCTAssertEqual(ref.aspectRaw, "2048 858")
        XCTAssertEqual(ref.frameRateRaw, "24 1")
    }

    /// Sound and subtitle track files have no picture geometry to state, and
    /// a MainSound carrying a ScreenAspectRatio would be its own defect.
    func testNonPictureEssenceHasNoGeometry() throws {
        let result = try MXFProbe.parse(pcmAudioMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/audio.mxf"))
        XCTAssertNil(result.aspectRaw)
        XCTAssertNil(result.frameRateRaw)
    }

    private let stereoscopicMXFOutput = """
    SMPTE 429 file essence type is JPEG 2000 stereoscopic pictures, (86400 edit units).
             AssetUUID: 11111111-2222-3333-4444-555555555555
        Label Set Type: SMPTE
                EditRate = 24/1
              SampleRate = 48/1
             AspectRatio = 2048/858
    """

    /// A 3D track file states 48 fps against a 24 fps edit rate, and the CPL's
    /// FrameRate is the picture's. Deriving it from the edit rate — the
    /// writer's fallback — would halve it, which is why the probe reads
    /// SampleRate for `frameRateRaw` rather than letting the writer guess.
    ///
    /// The edit rate is the OTHER number. The probe used to prefer SampleRate
    /// for both, so a stereoscopic asset reported 48/1 as its edit rate and
    /// the writer copied that into the CPL's `<EditRate>` — a rate the file
    /// does not have, and half the duration it does.
    func testStereoscopicFrameRateIsNotTheEditRate() throws {
        let result = try MXFProbe.parse(stereoscopicMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/3d.mxf"))
        XCTAssertEqual(result.frameRateRaw, "48 1", "SampleRate → CPL FrameRate")
        XCTAssertEqual(result.editRateNum, 24, "EditRate → CPL EditRate")
        XCTAssertEqual(result.editRateDen, 1)
    }

    func testClassifiesStereoscopicAsPicture() throws {
        let result = try MXFProbe.parse(stereoscopicMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/3d.mxf"))
        XCTAssertEqual(result.kind, .picture)
        XCTAssertTrue(result.isStereoscopic)
    }

    private let pcmAudioMXFOutput = """
    Interop file essence type is PCM audio, (172800 edit units).
             AssetUUID: aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
        Label Set Type: Interop
                EditRate = 24/1
    """

    func testClassifiesPCMAudioAsSound() throws {
        let result = try MXFProbe.parse(pcmAudioMXFOutput,
                                        fileURL: URL(fileURLWithPath: "/audio.mxf"))
        XCTAssertEqual(result.kind, .sound)
        XCTAssertEqual(result.standard, .interop)
        XCTAssertFalse(result.isStereoscopic)
    }

    // MARK: - Frame rate is read, never assumed
    //
    // Reported from a 25 fps package whose picture and sound both showed
    // 24/1 in the Bin. 24/1 was not a misread rate — it was the fallback the
    // parser reached when no rate line survived in the output, which is what
    // a probe killed by the 15 s watchdog leaves behind (asdcp-info prints
    // the essence-type line first and the descriptor block last). A guess
    // that happens to be the commonest DCP rate is the worst possible
    // fallback: it is indistinguishable from a correct read.

    /// The exact shape of a truncated probe: essence line present, rate lines
    /// never reached.
    private let truncatedOutput = """
    SMPTE 429 file essence type is JPEG 2000 pictures, (119350 edit units).
             AssetUUID: d022999d-afe6-4f29-8de7-dd82dc3819af
        Label Set Type: SMPTE
    """

    func testOutputWithNoRateIsRefusedRatherThanCalledTwentyFour() {
        XCTAssertThrowsError(try MXFProbe.parse(truncatedOutput,
                                                fileURL: URL(fileURLWithPath: "/reel1.mxf"))) { error in
            guard case MXFProbe.ProbeError.noEditRate = error else {
                XCTFail("Expected noEditRate, got \(error)")
                return
            }
        }
    }

    func testTwentyFiveFpsPictureIsReadAsTwentyFive() throws {
        let output = """
        SMPTE 429 file essence type is JPEG 2000 pictures, (119350 edit units).
                    EditRate = 25/1
                  SampleRate = 25/1
           ContainerDuration = 119350
                 AssetUUID: f468838a-fabb-4a66-b677-84a523c7779d
            Label Set Type: SMPTE
                  EditRate: 25/1
                SampleRate: 25/1
        """
        let result = try MXFProbe.parse(output, fileURL: URL(fileURLWithPath: "/pic.mxf"))
        XCTAssertEqual(result.editRateNum, 25)
        XCTAssertEqual(result.editRateDen, 1)
        XCTAssertEqual(result.frameRateRaw, "25 1")
    }

    /// A sound track file is wrapped at the picture rate; AudioSamplingRate is
    /// a separate field and must not be mistaken for it (48000/1 as an edit
    /// rate would make a 79-minute reel report as 2.5 seconds).
    func testSoundEditRateIsTheFrameRateNotTheSamplingRate() throws {
        let output = """
        SMPTE 429 file essence type is PCM audio, (119350 edit units).
                  SampleRate = 25/1
           ContainerDuration = 119350
           AudioSamplingRate = 48000/1
                ChannelCount = 6
            QuantizationBits = 24
                 AssetUUID: 8221f4cc-fa09-44e7-94ab-de0c0036dd87
            Label Set Type: SMPTE
                  EditRate: 25/1
         AudioSamplingRate: 48000/1
        """
        let result = try MXFProbe.parse(output, fileURL: URL(fileURLWithPath: "/snd.mxf"))
        XCTAssertEqual(result.kind, .sound)
        XCTAssertEqual(result.editRateNum, 25)
        XCTAssertEqual(result.editRateDen, 1)
    }

    /// The descriptor summary ("EditRate: n/d") outranks the header dump
    /// ("EditRate = n/d"), which is emitted once per track — the timecode
    /// track's comes first and is not necessarily the essence's.
    func testDescriptorSummaryOutranksTheTrackDump() throws {
        let output = """
        SMPTE 429 file essence type is JPEG 2000 pictures, (119350 edit units).
                    EditRate = 24/1
                    EditRate = 24/1
             Label Set Type: SMPTE
                   EditRate: 25/1
        """
        let result = try MXFProbe.parse(output, fileURL: URL(fileURLWithPath: "/pic.mxf"))
        XCTAssertEqual(result.editRateNum, 25,
                       "the descriptor's rate wins over a track's")
    }

    /// QuantizationBits = 24 sits two lines from the rate in every sound
    /// descriptor. A looser field match would have read it as one.
    func testUnrelatedFieldsEndingInTwentyFourAreNotRates() {
        XCTAssertNil(MXFProbe.parseRateField("""
            QuantizationBits = 24
            ChannelCount = 24
              FileDescriptor_SampleRate
        """))
    }

    func testRejectsNonMXF() {
        XCTAssertThrowsError(try MXFProbe.parse("File is not AS-DCP: /tmp/foo.bin",
                                               fileURL: URL(fileURLWithPath: "/foo.bin"))) { error in
            guard case MXFProbe.ProbeError.notMXF = error else {
                XCTFail("Expected notMXF, got \(error)")
                return
            }
        }
    }

    func testRejectsEmptyOutput() {
        XCTAssertThrowsError(try MXFProbe.parse("", fileURL: URL(fileURLWithPath: "/x"))) { error in
            guard case MXFProbe.ProbeError.notMXF = error else {
                XCTFail("Expected notMXF, got \(error)")
                return
            }
        }
    }

    func testEditRateWithFractionalRate() throws {
        // 23.976 fps is expressed as 24000/1001.
        let output = """
        SMPTE 429 file essence type is JPEG 2000 pictures, (172800 edit units).
                EditRate = 24000/1001
        """
        let result = try MXFProbe.parse(output, fileURL: URL(fileURLWithPath: "/x"))
        XCTAssertEqual(result.editRateNum, 24000)
        XCTAssertEqual(result.editRateDen, 1001)
        XCTAssertEqual(result.assetRef(filePath: "/x").editRateSeconds, 23.976, accuracy: 0.001)
    }

    // MARK: - End-to-end against the bundled asdcp-info

    /// Runs the full probe against the sample encrypted subtitle MXF (a
    /// private sample, skipped without it). Also skipped when the bundled
    /// asdcp-info can't be resolved (e.g. running `swift test` outside the app
    /// bundle without the override set).
    func testProbeRealEncryptedSubMXF() throws {
        let sampleURL = try PrivateFixtures.requireSample("encrypted_dcp/encrypted_sub.mxf")
        let digURL = try PrivateFixtures.requireSample("encrypted_dcp/test.dcpdig")

        // Resolve the bundled asdcp-info from the repo (works under SPM).
        let repoInfo = URL(fileURLWithPath: #file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: repoInfo.path),
                         "asdcp-info not executable at \(repoInfo.path)")
        MXFProbe.asdcpInfoOverride = repoInfo.path
        defer { MXFProbe.asdcpInfoOverride = nil }

        let result = try MXFProbe.probe(url: sampleURL)
        XCTAssertEqual(result.kind, .subtitle)
        XCTAssertEqual(result.standard, .smpte)
        XCTAssertEqual(result.durationEditUnits, 29773)
        XCTAssertEqual(result.language, "fr")
        XCTAssertTrue(result.isEncrypted)
        // The key the file names is the subtitle key its digest carries.
        let mdsk = try XCTUnwrap(DCPKeyBundle.loadAny(from: digURL).keys.first { $0.keyType == "MDSK" })
        XCTAssertEqual(result.keyID,
                       UUID(uuidString: String(mdsk.keyID.dropFirst("urn:uuid:".count))))
    }
}