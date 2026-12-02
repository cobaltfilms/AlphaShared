import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

/// Guards the composition-driven export trigger: a per-reel subtitle assigned
/// in the reel editor must be recognized as reel-editor-authored after the
/// composition round-trips through the project's featureMetadata, so the
/// Export DCP button enables.
final class AuthoredCompositionRoundTripTests: XCTestCase {

    func testComposedAuthoredSubtitleSurvivesFeatureMetadataRoundTrip() throws {
        var comp = DCPComposition(standard: .smpte, title: "T", editRateNum: 24, editRateDen: 1,
                                  reels: [DCPReel(uuid: UUID()), DCPReel(uuid: UUID())])
        comp.reels[0].subtitle = DCPAssetRef.projectSubtitle(trackID: UUID(), editRateNum: 24, duration: 240)
        comp.reels[1].subtitle = DCPAssetRef.projectSubtitle(trackID: UUID(), editRateNum: 24, duration: 240)
        let data = try JSONEncoder().encode(comp)
        let back = try JSONDecoder().decode(DCPComposition.self, from: data)
        XCTAssertEqual(back.reels.filter { $0.subtitle?.isReelEditorSubtitle == true }.count, 2)
    }

    /// Mirrors the exact user report: a two-reel DCP with both reels assigned
    /// project/empty subtitles round-trips through the SubtitleDocument
    /// featureMetadata key and still reads back as two authored reels.
    func testMultiReelProjectSubtitlesSurviveSubtitleDocumentRoundTrip() throws {
        var comp = DCPComposition(standard: .smpte, title: "TwoReel",
                                  editRateNum: 24, editRateDen: 1,
                                  reels: [DCPReel(uuid: UUID()), DCPReel(uuid: UUID())])
        comp.reels[0].subtitle = DCPAssetRef.projectSubtitle(trackID: UUID(), editRateNum: 24, duration: 240)
        comp.reels[1].subtitle = DCPAssetRef.projectSubtitle(trackID: UUID(), editRateNum: 24, duration: 240)

        var doc = SubtitleDocument()
        doc.featureMetadata = [DCPComposition.featureMetadataKey: try JSONEncoder().encode(comp)]

        let data = try JSONEncoder().encode(doc)
        let back = try JSONDecoder().decode(SubtitleDocument.self, from: data)
        guard let compData = back.featureMetadata?[DCPComposition.featureMetadataKey] else {
            return XCTFail("featureMetadata key missing after round-trip")
        }
        let backComp = try JSONDecoder().decode(DCPComposition.self, from: compData)
        XCTAssertEqual(backComp.reels.count, 2)
        XCTAssertEqual(backComp.reels.filter { $0.subtitle != nil }.count, 2)
        XCTAssertEqual(backComp.reels.filter { $0.subtitle?.isReelEditorSubtitle == true }.count, 2)
    }

    /// A project-sourced subtitle is authored by virtue of sourceTrackID even
    /// if the isAuthored flag is absent (e.g. a project saved by an earlier
    /// build) — the display and the export gate must agree.
    func testProjectSourcedSubtitleIsReelEditorAuthoredEvenWithoutFlag() {
        var ref = DCPAssetRef(uuid: UUID(), kind: .subtitle,
                              editRateNum: 24, intrinsicDuration: 240, duration: 240)
        ref.sourceTrackID = UUID()          // set, but isAuthored flag left false
        XCTAssertFalse(ref.isAuthored)
        XCTAssertTrue(ref.isReelEditorSubtitle)
        if case .projectTrack = ref.subtitleSource {} else {
            XCTFail("should read as a project-track subtitle")
        }
    }

    /// An imported subtitle MXF (filePath only, no sourceTrackID, not flagged)
    /// must NOT trigger composition-driven export — the ordinary VF flow stays.
    func testImportedSubtitleMXFIsNotReelEditorAuthored() {
        var ref = DCPAssetRef(uuid: UUID(), kind: .subtitle,
                              editRateNum: 24, intrinsicDuration: 240, duration: 240)
        ref.filePath = "/vol/OV/sub.mxf"
        XCTAssertFalse(ref.isReelEditorSubtitle)
    }
}
