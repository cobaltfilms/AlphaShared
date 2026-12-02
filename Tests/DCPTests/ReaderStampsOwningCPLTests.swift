import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead

// MARK: - The reader records which CPL it parsed a track out of
//
// `MultiCPLImportOwnershipTests` covers the consumer of that stamp. This covers
// the producer, which is where the fault actually was: the multi-reel path set
// it, the single-reel merged path did not, and nothing downstream could then
// tell one CPL's subtitles from another's.

final class ReaderStampsOwningCPLTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        registerAllFormats()
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cpl-stamp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
        try super.tearDownWithError()
    }

    /// A minimal ST 428-7 timed-text document with one cue.
    private func writeSubtitleXML(language: String, text: String) throws -> String {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
        <ContentTitleText>\(language) subtitles</ContentTitleText>
        <IssueDate>2026-08-18T00:00:00+00:00</IssueDate>
        <ReelNumber>1</ReelNumber>
        <Language>\(language)</Language>
        <EditRate>24 1</EditRate>
        <TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <LoadFont ID="FontID">urn:uuid:\(UUID().uuidString.lowercased())</LoadFont>
        <SubtitleList>
        <Font ID="FontID" Color="FFFFFFFF" Weight="normal" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00" FadeUpTime="00:00:00:00" FadeDownTime="00:00:00:00">
        <Text Valign="bottom" Vposition="8.0">\(text)</Text>
        </Subtitle>
        </Font>
        </SubtitleList>
        </SubtitleReel>
        """
        let url = scratch.appendingPathComponent("\(language).xml")
        try xml.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// One reel, one subtitle asset pointing at `path`.
    private func singleReelCPL(title: String, subtitlePath: String) -> DCPComposition {
        var composition = DCPComposition(uuid: UUID(), standard: .smpte, title: title)
        composition.editRateNum = 24
        composition.editRateDen = 1
        var reel = DCPReel(uuid: UUID())
        reel.picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                   intrinsicDuration: 240, duration: 240)
        reel.subtitle = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                                    intrinsicDuration: 240, duration: 240,
                                    filePath: subtitlePath)
        composition.reels = [reel]
        return composition
    }

    /// The regression, at the source: a single-reel CPL's parsed track must say
    /// which CPL it came from. Without it, a package of several such CPLs shows
    /// no subtitles at all.
    func testSingleReelImportStampsTheOwningCPL() throws {
        var composition = singleReelCPL(title: "FR-DE",
                                        subtitlePath: try writeSubtitleXML(language: "de", text: "Guten Tag"))
        let tracks = try DCPPackageReader.importSubtitleTracks(composition: &composition)

        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks.first?.subtitles.count, 1, "the cue itself must survive")
        XCTAssertEqual(tracks.first?.metadata[DCPPackageReader.reelCompositionMetadataKey],
                       composition.uuid.uuidString,
                       "a merged single-reel track must name the CPL it was parsed out of")
    }

    /// Two CPLs, two stamps, and they must differ — the whole point is telling
    /// one language version from another.
    func testEachCPLGetsItsOwnStamp() throws {
        var de = singleReelCPL(title: "FR-DE",
                               subtitlePath: try writeSubtitleXML(language: "de", text: "Guten Tag"))
        var en = singleReelCPL(title: "FR-EN",
                               subtitlePath: try writeSubtitleXML(language: "en", text: "Good day"))
        let deTracks = try DCPPackageReader.importSubtitleTracks(composition: &de)
        let enTracks = try DCPPackageReader.importSubtitleTracks(composition: &en)

        let deStamp = deTracks.first?.metadata[DCPPackageReader.reelCompositionMetadataKey]
        let enStamp = enTracks.first?.metadata[DCPPackageReader.reelCompositionMetadataKey]
        XCTAssertEqual(deStamp, de.uuid.uuidString)
        XCTAssertEqual(enStamp, en.uuid.uuidString)
        XCTAssertNotEqual(deStamp, enStamp)
    }

    /// The multi-reel path already stamped, and must keep doing so — it is the
    /// behaviour the single-reel path was brought into line with.
    func testMultiReelImportStillStampsEveryReelTrack() throws {
        var composition = singleReelCPL(title: "FR-NL",
                                        subtitlePath: try writeSubtitleXML(language: "nl", text: "Goedendag"))
        var second = DCPReel(uuid: UUID())
        second.picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                     intrinsicDuration: 240, duration: 240)
        second.subtitle = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                                      intrinsicDuration: 240, duration: 240,
                                      filePath: try writeSubtitleXML(language: "nl2", text: "Tot ziens"))
        composition.reels.append(second)

        let tracks = try DCPPackageReader.importSubtitleTracks(composition: &composition)
        XCTAssertEqual(tracks.count, 2)
        for track in tracks {
            XCTAssertEqual(track.metadata[DCPPackageReader.reelCompositionMetadataKey],
                           composition.uuid.uuidString)
            XCTAssertEqual(track.metadata[DCPPackageReader.reelLocalMetadataKey], "1")
        }
    }
}
