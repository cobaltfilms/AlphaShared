import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - The written CPL against the normative schema
//
// Every other marker test asserts something I decided was true. This one asks
// the standard. It builds a CPL carrying MainMarkers and validates it with
// `xmllint` against SMPTE-429-7-2006-CPL.xsd — the same schema ClairMeta uses.
//
// This is the check that would have caught the element-order rule if I had got
// it wrong, and it is the only one here that can catch a rule nobody thought
// to write a test for.
//
// SKIPS when xmllint or the schema is missing, so CI and a machine without
// ClairMeta installed are unaffected. That is a real weakness — a skipped test
// proves nothing — so the structural rules also have their own assertions in
// `MainMarkersTests`, which run everywhere.

final class MainMarkersSchemaTests: XCTestCase {

    /// ClairMeta vendors the SMPTE schemas; it is a documented optional
    /// dependency of this app, so its copy is the one to use rather than
    /// checking a second copy into the repo.
    private func schemaURL() -> URL? {
        let candidates = [
            "/Library/Frameworks/Python.framework/Versions/3.12/lib/python3.12/site-packages/clairmeta/xsd",
            "/opt/homebrew/lib/python3.12/site-packages/clairmeta/xsd",
            "/usr/local/lib/python3.12/site-packages/clairmeta/xsd",
        ]
        for dir in candidates {
            let url = URL(fileURLWithPath: dir)
                .appendingPathComponent("SMPTE-429-7-2006-CPL.xsd")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private func markerCPL() -> String {
        var picture = DCPAssetRef(uuid: UUID(), kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 14400, duration: 14400)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        let sound = DCPAssetRef(uuid: UUID(), kind: .sound, editRateNum: 24,
                                intrinsicDuration: 14400, duration: 14400)
        let composition = DCPComposition(uuid: UUID(), standard: .smpte,
                                         title: "Marker Probe",
                                         reels: [DCPReel(picture: picture, sound: sound)])

        var request = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte, sourceComposition: composition,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24)
        request.mediaMode = .reference
        request.markers = [0: DCPMarkerSet(
            compositionID: composition.uuid, reelIndex: 0,
            markers: [
                DCPMarker(label: .ffoc, offsetEditUnits: 1),
                DCPMarker(label: .ffmc, offsetEditUnits: 192, annotation: "moving credits"),
                DCPMarker(label: .ffec, offsetEditUnits: 14112),
                DCPMarker(label: .lfoc, offsetEditUnits: 14399),
            ])]

        return DCPPackageWriter.buildCPL(request: request, cplName: "Marker Probe",
                                         cplUUID: UUID(), subtitleRefs: [nil])
    }

    func testACPLWithMarkersValidatesAgainstST429_7() throws {
        try assertSchemaValid(markerCPL())
    }

    /// A picture ref that states no geometry — a reel assembled from a loose
    /// MXF before the probe learned to read it, and what a saved project still
    /// holds. The CPL must come out schema-valid anyway.
    ///
    /// This is the check that would have caught the shipped package. It also
    /// caught the first attempt at the fix: emitting FrameRate alone simply
    /// moved the error to "Expected is (ScreenAspectRatio)" — both children are
    /// required, and only xmllint says so plainly.
    func testACPLWhosePictureRefStatesNoGeometryStillValidates() throws {
        var picture = DCPAssetRef(uuid: UUID(), kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 14400, duration: 14400)
        picture.frameRateRaw = nil
        picture.aspectRaw = nil
        let sound = DCPAssetRef(uuid: UUID(), kind: .sound, editRateNum: 24,
                                intrinsicDuration: 14400, duration: 14400)
        let composition = DCPComposition(uuid: UUID(), standard: .smpte,
                                         title: "No geometry",
                                         reels: [DCPReel(picture: picture, sound: sound)])
        var request = DCPPackageWriter.Request(
            packageName: "P", standard: .smpte, sourceComposition: composition,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: "C", reels: [])],
            frameRate: .fps24)
        request.mediaMode = .reference
        // The composition's own declared picture size is the last-resort
        // source for the aspect, and ST 429-2 requires every picture asset in
        // the composition to agree with it.
        request.metadata = DCPPackageWriter.CompositionMetadata(
            fullContentTitle: "T", pictureWidth: 2048, pictureHeight: 858)

        let xml = DCPPackageWriter.buildCPL(request: request, cplName: "No geometry",
                                            cplUUID: UUID(), subtitleRefs: [nil])
        XCTAssertTrue(xml.contains("<FrameRate>24 1</FrameRate>"), xml)
        XCTAssertTrue(xml.contains("<ScreenAspectRatio>2048 858</ScreenAspectRatio>"), xml)
        try assertSchemaValid(xml)
    }

    /// Runs xmllint against the 429-7 schema — the same one ClairMeta uses,
    /// and the same check easyDCP performs first.
    private func assertSchemaValid(_ xml: String,
                                   file: StaticString = #filePath,
                                   line: UInt = #line) throws {
        guard let schema = schemaURL() else {
            throw XCTSkip("ClairMeta's SMPTE schemas are not installed on this machine")
        }
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint not available")
        }

        let cpl = FileManager.default.temporaryDirectory
            .appendingPathComponent("cpl-\(UUID().uuidString).xml")
        try xml.write(to: cpl, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: cpl) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xmllint")
        process.arguments = ["--noout", "--schema", schema.path, cpl.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()
        try process.run()
        let output = String(data: errors.fileHandleForReading.readDataToEndOfFile(),
                            encoding: .utf8) ?? ""
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0,
                       "the written CPL is not schema-valid:\n\(output)",
                       file: file, line: line)
    }
}
