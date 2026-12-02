import XCTest
import AlphaSubCore
import AlphaSubDCPNaming
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - RDD 52 §8.6.3, the declaration that makes a package Bv2.1
//
// A DCP can satisfy every Bv2.1 constraint and still not BE Bv2.1: the claim
// lives in one ExtensionMetadata triple inside the CompositionMetadataAsset.
// We wrote packages without it, and easyDCP failed all three CPLs for
// "'Application Profile' metadata extension missing".

final class Bv21DeclarationTests: XCTestCase {

    private func cpl(profile: DCPProfile?) -> String {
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
        r.profile = profile
        return DCPPackageWriter.buildCPL(request: r, cplName: "C",
                                         cplUUID: UUID(), subtitleRefs: [nil])
    }

    func testABv21ProjectDeclaresTheProfile() {
        let xml = cpl(profile: .smpteBv21)
        XCTAssertTrue(xml.contains("http://isdcf.com/ns/cplmd/app"))
        XCTAssertTrue(xml.contains("DCP Constraints Profile"))
        XCTAssertTrue(xml.contains("SMPTE-RDD-52:2020-Bv2.1"))
    }

    /// Plain SMPTE 422 must NOT claim Bv2.1 — declaring a constraint set the
    /// package does not follow is worse than declaring nothing.
    func testPlainSMPTEDoesNotClaimBv21() {
        XCTAssertFalse(cpl(profile: .smpte422).contains("SMPTE-RDD-52"))
    }

    /// An unset profile keeps the historical output exactly as it was.
    func testAnAbsentProfileChangesNothing() {
        XCTAssertFalse(cpl(profile: nil).contains("ExtensionMetadata"))
    }

    /// The round trip that matters: what we write is what our own reader
    /// recognises. The writer mirrors `declaresBv21Profile`, so a drift in
    /// either direction shows up here rather than in a validator report.
    func testTheReaderRecognisesWhatTheWriterDeclares() throws {
        let doc = try XMLDocument(xmlString: cpl(profile: .smpteBv21), options: [])
        XCTAssertTrue(DCPPackageReader.declaresBv21Profile(doc.rootElement()!))

        let plain = try XMLDocument(xmlString: cpl(profile: .smpte422), options: [])
        XCTAssertFalse(DCPPackageReader.declaresBv21Profile(plain.rootElement()!))
    }
}
