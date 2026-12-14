import XCTest
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubFormats
@testable import AlphaSubUI

/// The DCP overlay renderer draws what v1.7.7 drew.
///
/// The on-screen overlap check (`SubtitleOverlapCheck`) reads more of a DCP
/// file than the player does — it keeps each line's own anchor
/// (`TextBlock.dcpAnchor`) — and must never change the picture. These tests
/// pin that: where the ink of a line lands (numbers taken from the v1.7.7
/// renderer, the same lines on the same canvas), and that the renderer draws
/// the same bitmap whether or not the lines carry what the import remembers.
final class DCPOverlayRendererPinTests: XCTestCase {

    private let canvas = CGSize(width: 1998, height: 1080)
    private let picture = CGRect(x: 0, y: 0, width: 1998, height: 1080)

    /// The box of the pixels that carry ink: x0, y0, x1, y1, top-down.
    private func inkBox(_ image: CGImage) -> [Int]? {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                              | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where buf[(y * w + x) * 4 + 3] > 40 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return maxX < 0 ? nil : [minX, minY, maxX, maxY]
    }

    private func bytes(_ image: CGImage?) -> Data? {
        image?.dataProvider?.data as Data?
    }

    /// Eight lines, one at a time: bottom, centre and top anchors, the two
    /// halves of the picture, left and right speakers, italic and bold. The
    /// boxes are the v1.7.7 renderer's; two pixels of slack are for a
    /// system font that is not this exact build's.
    func testInkLandsWhereV177PutIt() throws {
        let cases: [(String, [TextSegment], VerticalPosition, HorizontalPosition, TextAlignment, [Int])] = [
            ("bottom 8", [TextSegment(text: "Bottom line, HEAVY", style: [])],
             .percentage(8), .centered, .center, [765, 952, 1234, 1003]),
            ("bottom 14.5 italic", [TextSegment(text: "Italic line, HEAVY", style: [.italic])],
             .percentage(14.5), .centered, .center, [789, 881, 1211, 932]),
            ("centre", [TextSegment(text: "Centre line, HEAVY", style: [])],
             .safeArea(.center), .centered, .center, [770, 517, 1227, 569]),
            ("percentage 53", [TextSegment(text: "Above the middle, HEAVY", style: [])],
             .percentage(53), .centered, .center, [688, 521, 1308, 572]),
            ("top", [TextSegment(text: "Top line, HEAVY", style: [])],
             .safeArea(.top), .centered, .center, [807, 33, 1190, 86]),
            ("percentage 90", [TextSegment(text: "Near the top, HEAVY", style: [])],
             .percentage(90), .centered, .center, [753, 121, 1246, 174]),
            ("left 10", [TextSegment(text: "Left speaker, HEAVY", style: [])],
             .percentage(8), .percentage(10), .left, [201, 951, 693, 1005]),
            ("right 90", [TextSegment(text: "Right speaker, HEAVY", style: [.bold])],
             .percentage(8), .percentage(90), .right, [1231, 950, 1798, 1006]),
        ]
        for (name, segments, vertical, horizontal, alignment, expected) in cases {
            let line = DCPLinePosition(segments: segments, vertical: vertical,
                                       horizontal: horizontal, alignment: alignment)
            let image = try XCTUnwrap(DCPOverlayRenderer.render(lines: [line], style: DCPOverlayStyle(),
                                                                canvasSize: canvas, pictureRect: picture), name)
            let box = try XCTUnwrap(inkBox(image), name)
            for (got, want) in zip(box, expected) {
                XCTAssertEqual(Double(got), Double(want), accuracy: 2, "\(name): \(box) against v1.7.7's \(expected)")
            }
        }
    }

    /// An imported file drawn cue by cue: the same bitmap with the anchors
    /// the import keeps, without them, and after a save and reopen.
    func testThePictureDoesNotDependOnWhatTheImportRemembers() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2014/DCST">
        <Id>urn:uuid:5d2c7f8e-1a7b-4f0e-9c55-0a1b2c3d4e5f</Id>
        <ContentTitleText>A Quiet Sea</ContentTitleText>
        <IssueDate>2026-12-01T00:00:00+00:00</IssueDate>
        <ReelNumber>1</ReelNumber><Language>en</Language>
        <EditRate>24 1</EditRate><TimeCodeRate>24</TimeCodeRate>
        <StartTime>00:00:00:00</StartTime>
        <SubtitleList><Font ID="f" Size="42">
        <Subtitle SpotNumber="1" TimeIn="00:00:01:00" TimeOut="00:00:03:00"><Text Valign="bottom" Vposition="14">Bottom, first</Text><Text Valign="bottom" Vposition="8">Bottom, second</Text></Subtitle>
        <Subtitle SpotNumber="2" TimeIn="00:00:04:00" TimeOut="00:00:06:00"><Text Valign="center" Vposition="-3">Centre, first</Text><Text Valign="center" Vposition="3">Centre, second</Text></Subtitle>
        <Subtitle SpotNumber="3" TimeIn="00:00:07:00" TimeOut="00:00:09:00"><Text Valign="top" Vposition="10">Top, first</Text><Text Valign="top" Vposition="16">Top, second</Text></Subtitle>
        <Subtitle SpotNumber="4" TimeIn="00:00:10:00" TimeOut="00:00:12:00"><Text Valign="bottom" Vposition="8" Halign="left" Hposition="10">Left speaker</Text><Text Valign="bottom" Vposition="8" Halign="right" Hposition="10">Right speaker</Text></Subtitle>
        <Subtitle SpotNumber="5" TimeIn="00:00:13:00" TimeOut="00:00:15:00"><Font Size="72" Italic="yes"><Text Valign="bottom" Vposition="8">Nested size</Text></Font></Subtitle>
        <Subtitle SpotNumber="6" TimeIn="00:00:16:00" TimeOut="00:00:18:00"><Text Valign="bottom" Vposition="8"><Ruby><Rb>Base</Rb><Rt>annotation</Rt></Ruby> text</Text></Subtitle>
        </Font></SubtitleList></SubtitleReel>
        """
        let track = try XCTUnwrap(DCPSMPTEImporter.import(Data(xml.utf8)).first)
        XCTAssertTrue(track.subtitles.flatMap(\.textBlocks).allSatisfy { $0.dcpAnchor != nil })
        var bare = track
        for s in bare.subtitles.indices {
            for b in bare.subtitles[s].textBlocks.indices { bare.subtitles[s].textBlocks[b].dcpAnchor = nil }
        }
        let reopened = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(track))

        func pictures(_ t: Track) throws -> [Data] {
            try t.subtitles.map { sub in
                let p = t.effectivePosition(for: sub)
                let lines = DCPLineResolver.lines(for: sub, cuePosition: DCPResolvedPosition(
                    vertical: p.vertical, horizontal: p.horizontal, alignment: p.alignment))
                let image = DCPOverlayRenderer.render(lines: lines, style: DCPOverlayStyle(),
                                                      canvasSize: canvas, pictureRect: picture)
                return try XCTUnwrap(bytes(image))
            }
        }
        let drawn = try pictures(track)
        XCTAssertEqual(drawn.count, 6)
        XCTAssertEqual(try pictures(bare), drawn)
        XCTAssertEqual(try pictures(reopened), drawn)
    }
}
