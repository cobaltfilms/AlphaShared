import XCTest
import CoreGraphics
import AlphaSubCore
import AlphaSubFormats
import AlphaSubUI
@testable import AlphaSubRender

// MARK: - The reference file has to show what the projector will
//
// AlphaDCP drew its subtitles twice: the player through DCPOverlayRenderer,
// which reads the package's own font points against the 792-point virtual
// screen and letterboxes to the CPL's active picture area — and the export
// through the viewer's compositor, driven by an appearance struct the host was
// filling with defaults. Two renderers, two answers, and the reference file
// was the one nobody could check against a projector.
//
// The fix is not to tune one until it resembles the other. It is to use the
// player's, and this is the test that says so: the same cue, through the export
// and through the renderer directly, has to come out identical.

final class DCPBurnInParityTests: XCTestCase {

    private let pixelSize = CGSize(width: 1998, height: 1080)   // DCI flat

    private func cue(_ text: String, vposition: Double) -> Subtitle {
        var s = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 0, s: 5, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(segments: [TextSegment(text: text)])])
        s.useCustomPosition = true
        s.verticalPosition = VerticalPosition.percentage(vposition)
        return s
    }

    private func style() -> DCPOverlayStyle {
        DCPOverlayStyle(fontPoints: 38,
                        isBold: true,
                        fillColor: CGColor(red: 1, green: 0.95, blue: 0.9, alpha: 1),
                        effectColor: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
                        effectWidth: 2.0,
                        useShadow: false)
    }

    private func job(withDCPStyle dcp: DCPOverlayStyle?,
                     track: Track,
                     stored: CGSize? = CGSize(width: 1998, height: 1080),
                     active: CGSize? = CGSize(width: 1998, height: 1080)) -> VideoExportJob {
        var j = VideoExportJob(sourceURL: URL(fileURLWithPath: "/tmp/in.mov"),
                               outputURL: URL(fileURLWithPath: "/tmp/out.mov"),
                               preset: PresetCatalog.builtIn.first { $0.id == "reference-h264" }
                                   ?? PresetCatalog.builtIn[0])
        j.burnInTrack = track
        j.dcpOverlayStyle = dcp
        j.storedPictureSize = stored
        j.activePictureSize = active
        return j
    }

    private func bytes(_ image: CGImage) -> Data {
        let w = image.width, h = image.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h,
                                bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return Data(buf)
    }

    /// The guarantee, stated as an equality: what the export burns in is what
    /// the player's renderer produces, pixel for pixel.
    func testTheExportDrawsExactlyWhatThePlayersRendererDoes() throws {
        let sub = cue("Une réplique du film", vposition: 7)
        let track = Track(name: "FR", language: "fr", subtitles: [sub], frameRate: .fps24)
        let provider = SubtitleOverlayProvider(job: job(withDCPStyle: style(), track: track),
                                               pixelSize: pixelSize,
                                               naturalSize: pixelSize,
                                               activePictureRect: nil)
        let fromExport = try XCTUnwrap(provider.overlay(at: 2.0))

        let lines = DCPLineResolver.lines(
            for: sub,
            cuePosition: DCPResolvedPosition(vertical: sub.verticalPosition,
                                             horizontal: sub.horizontalPosition,
                                             alignment: sub.alignment))
        let picture = DCPOverlayGeometry.pictureRect(
            in: pixelSize,
            storedPictureSize: CGSize(width: 1998, height: 1080),
            activePictureSize: CGSize(width: 1998, height: 1080),
            videoAspect: pixelSize.width / pixelSize.height)
        let fromPlayer = try XCTUnwrap(DCPOverlayRenderer.render(
            lines: lines, style: style(), canvasSize: pixelSize, pictureRect: picture))

        XCTAssertEqual(bytes(fromExport), bytes(fromPlayer))
    }

    /// Without a DCP style the track is not from a package, and the viewer's
    /// compositor stays in charge — this must not become the DCP path for
    /// every export in the application.
    func testATrackWithNoPackageStyleStillUsesTheViewersCompositor() throws {
        let sub = cue("Ordinary subtitle", vposition: 8)
        let track = Track(name: "EN", language: "en", subtitles: [sub], frameRate: .fps24)
        let provider = SubtitleOverlayProvider(job: job(withDCPStyle: nil, track: track),
                                               pixelSize: pixelSize,
                                               naturalSize: pixelSize,
                                               activePictureRect: nil)
        let plain = try XCTUnwrap(provider.overlay(at: 2.0))

        let dcp = SubtitleOverlayProvider(job: job(withDCPStyle: style(), track: track),
                                          pixelSize: pixelSize,
                                          naturalSize: pixelSize,
                                          activePictureRect: nil)
        let packaged = try XCTUnwrap(dcp.overlay(at: 2.0))
        XCTAssertNotEqual(bytes(plain), bytes(packaged),
                          "the two renderers must not be silently interchangeable")
    }

    /// A scope picture inside a flat container: the CPL's active area is what a
    /// Vposition is a fraction of. Ignoring it puts every cue in the black bar,
    /// which is the bug the player already fixed and the export had not.
    func testTheActivePictureAreaMovesTheCue() throws {
        let sub = cue("Bas de l'image", vposition: 7)
        let track = Track(name: "FR", language: "fr", subtitles: [sub], frameRate: .fps24)

        let fullFrame = SubtitleOverlayProvider(
            job: job(withDCPStyle: style(), track: track,
                     stored: CGSize(width: 1998, height: 1080),
                     active: CGSize(width: 1998, height: 1080)),
            pixelSize: pixelSize, naturalSize: pixelSize, activePictureRect: nil)
        let letterboxed = SubtitleOverlayProvider(
            job: job(withDCPStyle: style(), track: track,
                     stored: CGSize(width: 1998, height: 1080),
                     active: CGSize(width: 1998, height: 858)),   // scope in flat
            pixelSize: pixelSize, naturalSize: pixelSize, activePictureRect: nil)

        let a = try XCTUnwrap(fullFrame.overlay(at: 2.0))
        let b = try XCTUnwrap(letterboxed.overlay(at: 2.0))
        XCTAssertNotEqual(bytes(a), bytes(b),
                          "a Vposition is a fraction of the ACTIVE picture, not the container")
    }

    /// Cheap guard on the cache: two different cues must not return the first
    /// one's image because the key only looked at the text.
    func testTwoCuesDoNotShareOneCachedOverlay() throws {
        var first = cue("Première réplique", vposition: 7)
        first.startTime = Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24)
        first.endTime = Timecode(h: 0, m: 0, s: 2, f: 0, frameRate: .fps24)
        var second = cue("Seconde réplique, plus longue", vposition: 7)
        second.startTime = Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24)
        second.endTime = Timecode(h: 0, m: 0, s: 4, f: 0, frameRate: .fps24)
        let track = Track(name: "FR", language: "fr", subtitles: [first, second], frameRate: .fps24)
        let provider = SubtitleOverlayProvider(job: job(withDCPStyle: style(), track: track),
                                               pixelSize: pixelSize,
                                               naturalSize: pixelSize,
                                               activePictureRect: nil)
        let a = try XCTUnwrap(provider.overlay(at: 1.5))
        let b = try XCTUnwrap(provider.overlay(at: 3.5))
        XCTAssertNotEqual(bytes(a), bytes(b))
    }
}
