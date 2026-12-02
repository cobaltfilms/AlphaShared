import Foundation
import AppKit
import CoreText
import CoreGraphics
import AlphaSubCore

// MARK: - Placed overlay

/// A small overlay image plus where it lands on the output canvas
/// (top-down origin, output pixels). Keeps BITC/watermark renders tiny
/// instead of allocating full-raster images per frame.
struct PlacedOverlay {
    let image: CGImage
    let origin: CGPoint
}

// MARK: - BITC (burnt-in timecode)

/// Renders the classic reference-file timecode window: white monospaced
/// digits on a semi-opaque black box. One render per frame (the string
/// changes every frame); the box is small so this is cheap offline.
final class TimecodeBurnRenderer {
    private let frameRate: FrameRate
    private let startFrames: Int64
    private let outputSize: CGSize
    private let position: BITCOptions.Position
    private let font: NSFont
    private let boxHeight: CGFloat

    init(startTimecode: Timecode, outputSize: CGSize, position: BITCOptions.Position) {
        self.frameRate = startTimecode.frameRate
        self.startFrames = startTimecode.totalFrames
        self.outputSize = outputSize
        self.position = position
        // ~4.5% of raster height, matching common BITC conventions.
        self.boxHeight = max(outputSize.height * 0.045, 18)
        self.font = NSFont.monospacedDigitSystemFont(ofSize: boxHeight * 0.62, weight: .semibold)
    }

    /// Overlay for source frame `index` (0-based, pre-decimation).
    func overlay(forSourceFrame index: Int) -> PlacedOverlay? {
        let tc = Timecode(totalFrames: startFrames + Int64(index), frameRate: frameRate)
        guard let image = render(text: tc.smpteString) else { return nil }
        let x = (outputSize.width - CGFloat(image.width)) / 2
        let y: CGFloat = position == .top
            ? outputSize.height * 0.06
            : outputSize.height * 0.94 - CGFloat(image.height)
        return PlacedOverlay(image: image, origin: CGPoint(x: x, y: y))
    }

    private func render(text: String) -> CGImage? {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let textSize = str.size()
        let padH = boxHeight * 0.45
        let w = Int((textSize.width + padH * 2).rounded(.up))
        let h = Int(boxHeight.rounded(.up))
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.72))
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))

        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        str.draw(at: CGPoint(x: padH, y: (CGFloat(h) - textSize.height) / 2))
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

// MARK: - Watermark

/// Static watermark ("REFERENCE — NOT FOR BROADCAST"), rendered once and
/// composited on every frame, centered.
enum WatermarkRenderer {

    static func overlay(options: WatermarkOptions, outputSize: CGSize) -> PlacedOverlay? {
        let fontSize = max(outputSize.height * 0.042, 16)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(options.opacity.clamped01),
            .strokeColor: NSColor.black.withAlphaComponent(options.opacity.clamped01 * 0.8),
            .strokeWidth: -2.0,   // negative = stroke + fill
        ]
        let str = NSAttributedString(string: options.text, attributes: attrs)
        let textSize = str.size()
        let w = Int(textSize.width.rounded(.up)) + 4
        let h = Int(textSize.height.rounded(.up)) + 4
        guard w > 4, h > 4,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            return nil
        }
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        str.draw(at: CGPoint(x: 2, y: 2))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = ctx.makeImage() else { return nil }

        // 9-way placement with a safe-area margin.
        let margin = outputSize.height * 0.06
        let x: CGFloat
        switch options.horizontal {
        case .left: x = margin
        case .center: x = (outputSize.width - CGFloat(w)) / 2
        case .right: x = outputSize.width - CGFloat(w) - margin
        }
        let y: CGFloat
        switch options.vertical {
        case .top: y = margin
        case .middle: y = (outputSize.height - CGFloat(h)) / 2
        case .bottom: y = outputSize.height - CGFloat(h) - margin
        }
        return PlacedOverlay(image: image, origin: CGPoint(x: x, y: y))
    }
}

private extension Double {
    var clamped01: CGFloat { CGFloat(Swift.min(Swift.max(self, 0), 1)) }
}
