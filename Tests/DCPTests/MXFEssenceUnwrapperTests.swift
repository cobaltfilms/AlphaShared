import XCTest
@testable import AlphaSubDCPRead

/// Unwrapping essence back out of an MXF, against the real encrypted subtitle
/// asset in the private samples (`encrypted_dcp/`, skipped without it).
final class MXFEssenceUnwrapperTests: XCTestCase {

    private var samplesDir: URL { PrivateFixtures.sample("encrypted_dcp") }
    private var mxfURL: URL { samplesDir.appendingPathComponent("encrypted_sub.mxf") }
    private var digURL: URL { samplesDir.appendingPathComponent("test.dcpdig") }

    private var scratch: URL!

    /// The bundled binary, found in the source tree rather than through
    /// `resolvedTool()`: under `swift test` Bundle.main is the test runner, so
    /// the resource-bundle search that works in the app finds nothing here.
    private var tool: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-unwrap")
            .standardized.path
    }

    override func setUpWithError() throws {
        try XCTSkipIf(!FileManager.default.fileExists(atPath: mxfURL.path),
                      PrivateFixtures.skipMessage("encrypted_dcp/encrypted_sub.mxf",
                                                  in: PrivateFixtures.samplesVariable))
        try XCTSkipIf(!FileManager.default.isExecutableFile(atPath: tool),
                      "asdcp-unwrap is not in this checkout")
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("unwrap-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    private func subtitleKey() throws -> Data {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        return try XCTUnwrap(bundle.firstAESKey(keyType: "MDSK"))
    }

    func testEncryptedSubtitleMXFUnwrapsToXMLAndItsFont() throws {
        let written = try MXFEssenceUnwrapper.unwrap(mxf: mxfURL, into: scratch,
                                                     contentKey: try subtitleKey(),
                                                     toolOverride: tool)
        XCTAssertGreaterThanOrEqual(written.count, 2,
                                    "the document and the font it references")

        let xml = try XCTUnwrap(written.first { $0.pathExtension == "xml" },
                                "the subtitle document should end up named as XML")
        let text = try String(contentsOf: xml, encoding: .utf8)
        XCTAssertTrue(text.contains("SubtitleReel"))

        // The font rides in the same MXF and is written under its asset UUID —
        // the DCP naming convention, and what a re-wrap expects to find.
        XCTAssertTrue(written.contains { $0.pathExtension.isEmpty && $0 != xml },
                      "the referenced font should be extracted too")
    }

    func testTheWrongKeyFailsRatherThanWritingRubbish() throws {
        let bundle = try DCPKeyBundle.loadAny(from: digURL)
        let pictureKey = try XCTUnwrap(bundle.firstAESKey(keyType: "MDIK"))
        XCTAssertThrowsError(try MXFEssenceUnwrapper.unwrap(mxf: mxfURL, into: scratch,
                                                            contentKey: pictureKey,
                                                            toolOverride: tool))
        // Nothing half-written is left behind to be mistaken for a deliverable.
        let leftovers = (try? FileManager.default.contentsOfDirectory(at: scratch,
                                                                      includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(leftovers.allSatisfy { (try? Data(contentsOf: $0))?.isEmpty ?? true },
                      "a failed unwrap left non-empty files: \(leftovers.map(\.lastPathComponent))")
    }

    func testAMissingFileIsRefusedBeforeTheToolRuns() {
        let ghost = samplesDir.appendingPathComponent("no-such-asset.mxf")
        XCTAssertThrowsError(try MXFEssenceUnwrapper.unwrap(mxf: ghost, into: scratch,
                                                       toolOverride: tool)) { error in
            guard case MXFEssenceUnwrapper.UnwrapError.notAFile = error else {
                return XCTFail("expected .notAFile, got \(error)")
            }
        }
    }

    /// Beside the package, never inside it: a package with extra files in it is
    /// no longer the package that was validated.
    func testTheDefaultDestinationSitsBesideThePackage() {
        let packageRoot = URL(fileURLWithPath: "/Volumes/Media/DCP/FEATURE_OV")
        let asset = packageRoot.appendingPathComponent("SUB_abc.mxf")
        let destination = MXFEssenceUnwrapper.defaultDestination(for: asset, packageRoot: packageRoot)
        XCTAssertEqual(destination.deletingLastPathComponent().path, "/Volumes/Media/DCP")
        XCTAssertEqual(destination.lastPathComponent, "SUB_abc unwrapped")
    }
}

/// Separate from the class above, whose setUp skips without the samples.
final class MXFEssenceUnwrapperArgumentTests: XCTestCase {

    /// L8: an output stem that starts with "-" is passed as "./-…", never as
    /// something the tool could take for an option.
    func testStemStartingWithADashIsNotAnOption() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("unwrap-dash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let mxf = scratch.appendingPathComponent("-k.mxf")
        try Data("not really an mxf".utf8).write(to: mxf)
        // A stand-in tool: records its arguments and writes one output file.
        let tool = scratch.appendingPathComponent("fake-unwrap")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > args.txt\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let out = scratch.appendingPathComponent("out")

        _ = try MXFEssenceUnwrapper.unwrap(mxf: mxf, into: out, toolOverride: tool.path)
        let args = try String(contentsOf: out.appendingPathComponent("args.txt"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(args, [mxf.path, "./-k"])
    }
}
