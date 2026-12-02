import XCTest
@testable import AlphaSubCore

/// Media linkage must survive an undo.
///
/// The link (which file is loaded, its shot changes, leader and programme
/// start) is set by loading media and by detection runs — none of which take
/// an undo snapshot — yet it is stored inside the document. Restoring a
/// snapshot taken before the video was loaded therefore used to unlink it
/// silently, and the next save wrote a project with no video in it.
final class MediaLinkPreservationTests: XCTestCase {

    private let dcpKey = "dcp_composition"

    private func document(media: MediaReference?, feature: [String: Data]? = nil) -> SubtitleDocument {
        var doc = SubtitleDocument()
        doc.mediaReference = media
        doc.featureMetadata = feature
        return doc
    }

    func testUndoingPastTheVideoLoadKeepsTheVideoLinked() {
        // Snapshot taken before any media was loaded…
        var snapshot = document(media: nil)
        // …and the live document, with a video linked since.
        let live = document(media: MediaReference(url: URL(fileURLWithPath: "/tmp/film.mp4")))

        snapshot.adoptMediaLink(from: live)

        XCTAssertEqual(snapshot.mediaReference?.url.path, "/tmp/film.mp4",
                       "undo unlinked the video")
    }

    func testDetectionResultsRideAlongWithTheLink() {
        var snapshot = document(media: MediaReference(url: URL(fileURLWithPath: "/tmp/film.mp4")))
        var live = MediaReference(url: URL(fileURLWithPath: "/tmp/film.mp4"))
        live.shotChanges = [1.0, 2.5, 9.75]
        live.leaderSeconds = 8.0

        snapshot.adoptMediaLink(from: document(media: live))

        XCTAssertEqual(snapshot.mediaReference?.shotChanges, [1.0, 2.5, 9.75])
        XCTAssertEqual(snapshot.mediaReference?.leaderSeconds, 8.0)
    }

    func testDCPCompositionSurvivesUndo() {
        let composition = Data("composition".utf8)
        var snapshot = document(media: nil, feature: nil)
        let live = document(media: nil, feature: [dcpKey: composition])

        snapshot.adoptMediaLink(from: live, featureKeys: [dcpKey])

        XCTAssertEqual(snapshot.featureMetadata?[dcpKey], composition)
    }

    func testUnlistedFeaturePayloadsStillUndoNormally() {
        // AI revision logs are document content, not linkage — they must revert.
        let oldLog = Data("old".utf8)
        var snapshot = document(media: nil, feature: ["ai": oldLog])
        let live = document(media: nil, feature: ["ai": Data("new".utf8)])

        snapshot.adoptMediaLink(from: live, featureKeys: [dcpKey])

        XCTAssertEqual(snapshot.featureMetadata?["ai"], oldLog,
                       "only linkage keys may be carried across an undo")
    }

    func testLinkageIsMirroredExactlyIncludingRemoval() {
        // Nothing linked now → the restored document must not resurrect an old link.
        var snapshot = document(media: MediaReference(url: URL(fileURLWithPath: "/tmp/stale.mp4")),
                                feature: [dcpKey: Data("stale".utf8)])
        let live = document(media: nil, feature: nil)

        snapshot.adoptMediaLink(from: live, featureKeys: [dcpKey])

        XCTAssertNil(snapshot.mediaReference)
        XCTAssertNil(snapshot.featureMetadata?[dcpKey])
    }

    /// The end-to-end symptom: a project saved after an undo still carries the video.
    func testSavedProjectKeepsTheVideoAfterAnUndo() throws {
        var snapshot = document(media: nil)
        let live = document(media: MediaReference(url: URL(fileURLWithPath: "/tmp/film.mp4")))
        snapshot.adoptMediaLink(from: live)

        let data = try JSONEncoder().encode(snapshot)
        let reopened = try JSONDecoder().decode(SubtitleDocument.self, from: data)
        XCTAssertEqual(reopened.mediaReference?.url.path, "/tmp/film.mp4")
    }
}
