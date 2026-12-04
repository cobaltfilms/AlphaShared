import XCTest
import CoreGraphics
import ImageIO
import AlphaSubCore
import AlphaSubUI
@testable import AlphaSubRender

/// Issue #49: subtitles as a PNG sequence with a conform list, for deliveries
/// that take the text as picture rather than as a text track.
final class PNGSubtitleSequenceTests: XCTestCase {

    private func cue(_ text: String, from: Int64, to: Int64) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: from, frameRate: .fps25),
                 endTime: Timecode(totalFrames: to, frameRate: .fps25),
                 textBlocks: [TextBlock(plainText: text)])
    }

    private var track: Track {
        Track(name: "Reel 1 FR",
              subtitles: [cue("Bonjour.", from: 25, to: 100),
                          cue("Deux lignes\nici.", from: 150, to: 240),
                          cue("Comma, and \"quotes\".", from: 300, to: 375)],
              frameRate: .fps25)
    }

    private var options: PNGSubtitleSequence.Options {
        var o = PNGSubtitleSequence.Options()
        o.frameSize = CGSize(width: 640, height: 360)   // small: these tests rasterise
        o.baseName = "reel1_fr"
        o.reelName = "REEL1FR"
        return o
    }

    // MARK: Rendering

    func testRendersOnePNGPerCue() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.map(\.filename),
                       ["reel1_fr_0001.png", "reel1_fr_0002.png", "reel1_fr_0003.png"])
    }

    func testEmptyCuesAreSkippedRatherThanEmittedBlank() {
        var t = track
        t.subtitles.insert(cue("   ", from: 0, to: 10), at: 0)
        let items = PNGSubtitleSequence.render(track: t, options: options)
        XCTAssertEqual(items.count, 3, "a whitespace-only cue must not become a blank still")
        // Numbering stays contiguous, so the conform list has no gaps.
        XCTAssertEqual(items.map(\.index), [1, 2, 3])
    }

    func testOutputIsAPNGOfTheRequestedSizeWithAlpha() throws {
        let item = try XCTUnwrap(PNGSubtitleSequence.render(track: track, options: options).first)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(item.png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(src) as String?, "public.png")
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(image.width, 640)
        XCTAssertEqual(image.height, 360)
        XCTAssertNotEqual(image.alphaInfo, .none, "the stills must carry an alpha channel to composite")
    }

    /// The frame is mostly transparent — text over nothing. A fully opaque or
    /// fully empty frame would both mean the compositor misfired.
    func testFrameIsTransparentExceptWhereTheTextIs() throws {
        let item = try XCTUnwrap(PNGSubtitleSequence.render(track: track, options: options).first)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(item.png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))

        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        var opaque = 0
        for i in stride(from: 3, to: pixels.count, by: 4) where pixels[i] > 8 { opaque += 1 }
        XCTAssertGreaterThan(opaque, 0, "nothing was drawn")
        XCTAssertLessThan(opaque, w * h / 2, "the frame should be mostly transparent")
    }

    // MARK: Conform lists

    func testEDLHasOneEventPerCueAtItsTimecode() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        let edl = PNGSubtitleSequence.edl(items: items, options: options)
        XCTAssertTrue(edl.hasPrefix("TITLE: REEL1_FR"))
        XCTAssertTrue(edl.contains("FCM: NON-DROP FRAME"))
        // Cue 1 runs 25→100 frames at 25 fps = 00:00:01:00 → 00:00:04:00.
        XCTAssertTrue(edl.contains("00:00:01:00 00:00:04:00"), edl)
        XCTAssertTrue(edl.contains("* FROM CLIP NAME: reel1_fr_0001.png"), edl)
        XCTAssertEqual(edl.components(separatedBy: "FROM CLIP NAME").count - 1, 3)
    }

    /// #88: a PNG lasts one frame. Each event takes one frame of source and
    /// holds it with an M2 000.0 line, the form Resolve relinks; a source as
    /// long as the cue was refused for want of source duration.
    func testEDLEventsAreFreezeFramesOfOneSourceFrame() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        let edl = PNGSubtitleSequence.edl(items: items, options: options)
        let lines = edl.components(separatedBy: "\r\n")
        let events = lines.filter { $0.range(of: #"^\d{3}  "#, options: .regularExpression) != nil }
        let speeds = lines.filter { $0.hasPrefix("M2") }
        XCTAssertEqual(events.count, 3, edl)
        XCTAssertEqual(speeds.count, 3, edl)
        // Cue 1: one source frame, record 00:00:01:00 → 00:00:04:00.
        XCTAssertEqual(events[0], "001  REEL1FR  V     C        00:00:00:00 00:00:00:01 00:00:01:00 00:00:04:00")
        // The M2 line follows its event, in the columns Resolve read.
        let first = lines.firstIndex(of: events[0])!
        XCTAssertEqual(lines[first + 1], "M2   REEL1FR        000.0                00:00:00:00")
        XCTAssertFalse(edl.contains("00:00:00:00 00:00:03:00"), "no source as long as the cue")
        for event in events {
            XCTAssertTrue(event.contains(" 00:00:00:00 00:00:00:01 "), event)
        }
    }

    func testEDLFlattensMultiLineText() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        let edl = PNGSubtitleSequence.edl(items: items, options: options)
        XCTAssertTrue(edl.contains("Deux lignes / ici."), edl)
        XCTAssertFalse(edl.contains("Deux lignes\nici."))
    }

    func testCSVHasAHeaderAndOneRowPerCue() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        let csv = PNGSubtitleSequence.csv(items: items, options: options)
        let rows = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows[0], "File,Number,In,Out,Duration (frames),Text")
        XCTAssertTrue(rows[1].hasPrefix("reel1_fr_0001.png,1,00:00:01:00,00:00:04:00,75,"))
    }

    func testCSVQuotesCommasAndQuotes() {
        let items = PNGSubtitleSequence.render(track: track, options: options)
        let csv = PNGSubtitleSequence.csv(items: items, options: options)
        XCTAssertTrue(csv.contains("\"Comma, and \"\"quotes\"\".\""), csv)
    }

    // MARK: Exporter

    func testExportProducesThePNGsPlusBothLists() throws {
        var opts = ExportOptions()
        opts.extra["png_frame_size"] = "640x360"
        let result = try PNGSequenceExporter.exportToFiles([track], options: opts)
        let names = result.files.map(\.filename)
        XCTAssertEqual(names.filter { $0.hasSuffix(".png") }.count, 3)
        XCTAssertEqual(names.filter { $0.hasSuffix(".edl") }.count, 1)
        XCTAssertEqual(names.filter { $0.hasSuffix(".csv") }.count, 1)
    }

    /// Track names go into filenames, so the spaces and separators a real track
    /// name carries must not produce paths or broken names.
    func testTrackNameIsSanitisedIntoTheFilenameStem() throws {
        var opts = ExportOptions()
        opts.extra["png_frame_size"] = "640x360"
        let result = try PNGSequenceExporter.exportToFiles([track], options: opts)
        XCTAssertTrue(result.files.contains { $0.filename == "Reel_1_FR_0001.png" },
                      result.files.map(\.filename).description)
    }

    /// #74 — the name typed in the save panel numbers the whole sequence.
    ///
    /// The app used to write the files and then rename the first one to what
    /// the operator had typed, which by construction could only ever touch one
    /// still: `chosen.png` followed by `Reel_1_FR_0002.png`, with both conform
    /// lists under the track's name too. The stem has to reach the exporter
    /// before it names anything.
    func testChosenBaseNameNumbersEveryFile() throws {
        var opts = ExportOptions()
        opts.extra["png_frame_size"] = "640x360"
        opts.extra["png_base_name"] = "MyFilm reel 1"
        let result = try PNGSequenceExporter.exportToFiles([track], options: opts)
        let names = result.files.map(\.filename)
        XCTAssertEqual(names.filter { $0.hasPrefix("MyFilm_reel_1_") && $0.hasSuffix(".png") }.count, 3, names.description)
        XCTAssertTrue(names.contains("MyFilm_reel_1.edl"), names.description)
        XCTAssertTrue(names.contains("MyFilm_reel_1.csv"), names.description)
        XCTAssertFalse(names.contains { $0.hasPrefix("Reel_1_FR") }, names.description)
    }

    /// An absent or blank stem leaves the track's own name doing the naming,
    /// so every caller that predates the save-panel plumbing is unchanged.
    func testBlankBaseNameFallsBackToTheTrackName() throws {
        var opts = ExportOptions()
        opts.extra["png_frame_size"] = "640x360"
        opts.extra["png_base_name"] = "   "
        let result = try PNGSequenceExporter.exportToFiles([track], options: opts)
        XCTAssertTrue(result.files.contains { $0.filename == "Reel_1_FR_0001.png" },
                      result.files.map(\.filename).description)
    }

    func testUnparseableFrameSizeFallsBackToTheDefault() throws {
        var opts = ExportOptions()
        opts.extra["png_frame_size"] = "not-a-size"
        let result = try PNGSequenceExporter.exportToFiles([track], options: opts)
        let png = try XCTUnwrap(result.files.first { $0.filename.hasSuffix(".png") })
        let src = try XCTUnwrap(CGImageSourceCreateWithData(png.data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(image.width, 1920)
    }

    /// There is no single blob that means "a folder of stills and a conform
    /// list", so the single-file entry point must refuse rather than write
    /// something misleading.
    func testSingleFileExportIsRefused() {
        XCTAssertThrowsError(try PNGSequenceExporter.export([track], options: nil))
    }

    func testExportingATrackWithNoTextThrows() {
        let empty = Track(name: "Empty", subtitles: [cue("  ", from: 0, to: 25)], frameRate: .fps25)
        XCTAssertThrowsError(try PNGSequenceExporter.exportToFiles([empty], options: nil))
    }

    // MARK: Viewer appearance (#55)

    /// The export dialog passes the document's own appearance as a JSON blob
    /// so the stills match the viewer. The blob must win over any legacy
    /// per-field overrides travelling in the same ExportOptions.
    func testAppearanceBlobWinsOverLegacyFields() throws {
        var opts = ExportOptions()
        opts.fontName = "Courier"
        opts.fontSize = 12
        var appearance = SubtitleAppearance(fontName: "Menlo", fontSize: 30, isBold: true)
        appearance.showBorder = false
        opts.extra["png_appearance"] = String(decoding: try JSONEncoder().encode(appearance),
                                              as: UTF8.self)
        let resolved = PNGSequenceExporter.appearance(from: opts)
        XCTAssertEqual(resolved.fontName, "Menlo")
        XCTAssertEqual(resolved.fontSize, 30)
        XCTAssertTrue(resolved.isBold)
        XCTAssertFalse(resolved.showBorder)
    }

    /// Even if the viewer's appearance has a background box, the stills must
    /// not draw one — they composite over picture.
    func testAppearanceBlobNeverDrawsABackgroundBox() throws {
        var opts = ExportOptions()
        var appearance = SubtitleAppearance()
        appearance.showBackground = true
        opts.extra["png_appearance"] = String(decoding: try JSONEncoder().encode(appearance),
                                              as: UTF8.self)
        XCTAssertFalse(PNGSequenceExporter.appearance(from: opts).showBackground)
    }

    /// The document's display settings (default position, line spacing) ride
    /// along as a blob too, so cue placement matches the viewer.
    func testDisplayBlobCarriesTheViewerPositioning() throws {
        var opts = ExportOptions()
        var display = SubtitleDisplaySettings()
        display.vPosition = 12.5
        display.lineSpacing = 9
        opts.extra["png_display"] = String(decoding: try JSONEncoder().encode(display),
                                           as: UTF8.self)
        let resolved = PNGSequenceExporter.display(from: opts)
        XCTAssertEqual(resolved.vPosition, 12.5)
        XCTAssertEqual(resolved.lineSpacing, 9)
    }

    /// Callers that predate the blobs (or a menu export with no options) keep
    /// the old behaviour: individual fields map onto the cinema preset.
    func testLegacyFieldsStillApplyWithoutBlobs() {
        var opts = ExportOptions()
        opts.fontName = "Courier"
        opts.fontSize = 18
        opts.boldFont = true
        opts.borderWidth = 2
        opts.vPosition = 15
        let appearance = PNGSequenceExporter.appearance(from: opts)
        XCTAssertEqual(appearance.fontName, "Courier")
        XCTAssertEqual(appearance.fontSize, 18)
        XCTAssertTrue(appearance.isBold)
        XCTAssertEqual(appearance.borderWidth, 2)
        XCTAssertEqual(PNGSequenceExporter.display(from: opts).vPosition, 15)
    }
}
