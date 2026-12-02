import XCTest
import CoreGraphics
import CryptoKit
import Foundation
import AlphaSubCore
@testable import AlphaSubUI

/// A DCP cue whose lines carry their own Vposition takes the compositor's
/// per-line path. That path used to rebuild each line from `DCPLinePosition.text`
/// — a property that drops styling by design — so a word set in italics inside
/// a two-line DCP cue rendered upright, while the same word in a one-line cue
/// kept its italics. Nothing failed and nothing logged; it only showed on the
/// picture.
final class PerLineStylingTests: XCTestCase {

    private func cue(italicSecondWord: Bool) -> Subtitle {
        let style: TextStyle = italicSecondWord ? .italic : []
        return Subtitle(
            startTime: Timecode(totalFrames: 0, frameRate: .fps24),
            endTime: Timecode(totalFrames: 48, frameRate: .fps24),
            textBlocks: [
                TextBlock(segments: [TextSegment(text: "The ", style: []),
                                     TextSegment(text: "weather", style: style),
                                     TextSegment(text: " is calmer.", style: [])],
                          verticalPosition: .percentage(16)),
                TextBlock(segments: [TextSegment(text: "We have enough rope now.", style: [])],
                          verticalPosition: .percentage(9)),
            ])
    }

    /// A digest rather than the pixels: a failing byte-array comparison
    /// prints megabytes of numbers and buries the one line that matters.
    private func render(_ subtitle: Subtitle) -> String {
        let size = CGSize(width: 800, height: 450)
        guard let image = SubtitleFrameCompositor.renderOverlay(
            subtitle: subtitle,
            effectiveVertical: .percentage(9),
            effectiveHorizontal: .centered,
            effectiveAlignment: .center,
            appearance: SubtitleAppearance(),
            display: SubtitleDisplaySettings(),
            pixelSize: size) else { return "" }
        var buf = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ctx = CGContext(data: &buf, width: image.width, height: image.height,
                            bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Insecure.SHA1.hash(data: Data(buf)).map { String(format: "%02x", $0) }.joined()
    }

    /// Italicising one word of a per-line-positioned cue must change the
    /// picture. Identical bitmaps mean the styling never reached the renderer.
    func testItalicSurvivesThePerLinePath() throws {
        let upright = render(cue(italicSecondWord: false))
        let italic = render(cue(italicSecondWord: true))
        XCTAssertFalse(upright.isEmpty, "the compositor drew nothing")
        XCTAssertNotEqual(upright, italic,
                          "italicising a word changed nothing — the per-line path dropped the styling")
    }
}
