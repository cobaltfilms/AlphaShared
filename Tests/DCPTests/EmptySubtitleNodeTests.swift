import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPWrite

// MARK: - The placeholder subtitle must not be an empty XML node
//
// A reel with no subtitles of its own still gets a subtitle asset, because
// some servers reject a zero-cue timed-text track. The placeholder is one cue
// carrying a single space — deliberately non-printing, deliberately not empty.
//
// It came out of the writer as `<Text …></Text>`, and easyDCP failed the
// package for it: "At least 1 empty XML nodes encountered. This might prevent
// the whole subtitle document from being displayed on some servers." So the
// asset that exists to avoid one server-side rejection was causing another.

final class EmptySubtitleNodeTests: XCTestCase {

    private func exportedXML(_ track: Track) throws -> String {
        let data = try DCPSMPTEExporter.export([track], options: ExportOptions?.none)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func textNodes(in xml: String) -> [String] {
        var found: [String] = []
        var rest = Substring(xml)
        while let open = rest.range(of: "<Text"),
              let gt = rest[open.upperBound...].firstIndex(of: ">"),
              let close = rest.range(of: "</Text>", range: gt..<rest.endIndex) {
            found.append(String(rest[rest.index(after: gt)..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return found
    }

    /// The whole point: a placeholder that ships must carry character data.
    func testTheReelPlaceholderIsNotAnEmptyNode() throws {
        let track = EmptySubtitleGenerator.makeReelTrack(
            language: LanguageCode("fr"), frameRate: .fps24,
            startFrame: 0, durationFrames: 240)

        let nodes = textNodes(in: try exportedXML(track))
        XCTAssertFalse(nodes.isEmpty, "the placeholder must produce a <Text> element")
        for node in nodes {
            XCTAssertFalse(node.isEmpty,
                           "<Text></Text> is the empty node easyDCP rejects — the "
                             + "placeholder's space has to survive to the XML")
        }
    }

    /// Same for the composition-time generator, which feeds the other path.
    func testThePlainPlaceholderIsNotAnEmptyNode() throws {
        let track = EmptySubtitleGenerator.makeTrack(
            language: LanguageCode("fr"), frameRate: .fps24)

        for node in textNodes(in: try exportedXML(track)) {
            XCTAssertFalse(node.isEmpty)
        }
    }

    /// Non-printing is the requirement, not invisible-to-XML. A placeholder
    /// that drew a visible glyph on the screen would be a different bug.
    func testThePlaceholderPrintsNothingVisible() throws {
        let track = EmptySubtitleGenerator.makeReelTrack(
            language: LanguageCode("fr"), frameRate: .fps24,
            startFrame: 0, durationFrames: 240)

        for node in textNodes(in: try exportedXML(track)) {
            XCTAssertTrue(node.allSatisfy { $0 == " " || $0 == "\u{00A0}" },
                          "the placeholder must stay non-printing, not gain real text")
        }
    }

    /// A real cue is unaffected — this fix must not start padding content.
    func testARealCueIsUntouched() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 24, frameRate: .fps24),
                           endTime: Timecode(totalFrames: 48, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "Bonjour")])
        let track = Track(name: "FR", language: LanguageCode("fr"), subtitles: [cue])

        XCTAssertEqual(textNodes(in: try exportedXML(track)), ["Bonjour"])
    }
}

// MARK: - Where the space was actually lost

extension EmptySubtitleNodeTests {

    /// The generator and the writer both keep the space, so the loss happens
    /// between them — the placeholder is stored in the project and comes back
    /// out at export time.
    func testThePlaceholderSurvivesAJSONRoundTrip() throws {
        let track = EmptySubtitleGenerator.makeReelTrack(
            language: LanguageCode("fr"), frameRate: .fps24,
            startFrame: 0, durationFrames: 240)

        let data = try JSONEncoder().encode(track)
        let back = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertEqual(back.subtitles.first?.textBlocks.first?.segments.first?.text, " ",
                       "the placeholder's space must survive being saved and reopened")

        for node in textNodes(in: try exportedXML(back)) {
            XCTAssertFalse(node.isEmpty)
        }
    }
}

// MARK: - The invariant, enforced at the writer

extension EmptySubtitleNodeTests {

    /// Whatever upstream produced it, the XML must never carry `<Text></Text>`.
    /// The generator and the JSON round trip both keep the placeholder's
    /// space, yet a shipped package still contained an empty node — so the
    /// guarantee belongs at the one place the XML is written, not spread
    /// across every path that can build a cue.
    func testACueWithNoTextStillProducesANonEmptyNode() throws {
        let cue = Subtitle(startTime: Timecode(totalFrames: 96, frameRate: .fps24),
                           endTime: Timecode(totalFrames: 240, frameRate: .fps24),
                           textBlocks: [TextBlock(plainText: "")])
        let track = Track(name: "FR", language: LanguageCode("fr"), subtitles: [cue])

        let nodes = textNodes(in: try exportedXML(track))
        XCTAssertEqual(nodes.count, 1)
        XCTAssertFalse(nodes[0].isEmpty,
                       "an empty <Text> fails easyDCP for the whole document")
        XCTAssertTrue(nodes[0].allSatisfy { $0 == " " },
                      "the substitute must stay non-printing")
    }
}
