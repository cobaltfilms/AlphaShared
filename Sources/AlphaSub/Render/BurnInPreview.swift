import Foundation
import AppKit
import CoreGraphics
import AlphaSubCore

// MARK: - Seeing the reference marks before you burn them
//
// A timecode window and a watermark are burned into the picture and cannot be
// taken out again. Until now they were configured blind: three pickers, a
// slider, and no way to find out where any of it landed short of exporting a
// file and opening it.
//
// This composes what the export will draw, using the SAME renderers the export
// uses — not a re-implementation that agrees with them today and drifts by
// Tuesday. Every metric in those renderers is proportional to the raster
// height (the timecode box is 4.5% of it, the watermark's margin 6%), so
// rendering into a small canvas of the right ASPECT gives a geometrically
// exact miniature of the real thing.

public enum BurnInPreview {

    /// The picture the marks are drawn over. A real frame when the caller has
    /// one to hand; otherwise a card that at least tells the truth about the
    /// raster and its safe area.
    public enum Backdrop {
        case image(CGImage)
        case card
    }

    /// Composes a preview at `size` (in points; the caller picks the width and
    /// the aspect it wants to show).
    ///
    /// `frameIndex` only moves the timecode on, so the operator can see real
    /// digits rather than a placeholder; it costs one small render.
    public static func image(size: CGSize,
                             backdrop: Backdrop = .card,
                             bitc: BITCOptions? = nil,
                             watermark: WatermarkOptions? = nil,
                             frameIndex: Int = 0,
                             frameRate: FrameRate = .fps24) -> CGImage? {
        let w = Int(size.width.rounded())
        let h = Int(size.height.rounded())
        guard w > 16, h > 16,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }

        let canvas = CGSize(width: CGFloat(w), height: CGFloat(h))
        let full = CGRect(origin: .zero, size: canvas)

        switch backdrop {
        case .image(let picture):
            ctx.draw(picture, in: full)
        case .card:
            drawCard(in: ctx, size: canvas)
        }

        // The renderers place in a TOP-DOWN coordinate space (output pixels
        // from the top-left); CoreGraphics draws bottom-up. Flipping here, once,
        // keeps the placement arithmetic identical to the export's.
        func place(_ overlay: PlacedOverlay) {
            let rect = CGRect(x: overlay.origin.x,
                              y: canvas.height - overlay.origin.y - CGFloat(overlay.image.height),
                              width: CGFloat(overlay.image.width),
                              height: CGFloat(overlay.image.height))
            ctx.draw(overlay.image, in: rect)
        }

        if let bitc {
            let start = bitc.startTimecode ?? Timecode(totalFrames: 0, frameRate: frameRate)
            let renderer = TimecodeBurnRenderer(startTimecode: start,
                                                outputSize: canvas,
                                                position: bitc.position)
            if let overlay = renderer.overlay(forSourceFrame: frameIndex) { place(overlay) }
        }
        if let watermark,
           let overlay = WatermarkRenderer.overlay(options: watermark, outputSize: canvas) {
            place(overlay)
        }
        return ctx.makeImage()
    }

    /// A stand-in picture: mid grey, a grid to judge placement against, and the
    /// 6% margin the watermark is placed inside drawn as a guide. Deliberately
    /// not black — a white watermark on black reads as far more legible than it
    /// will be over a real shot.
    private static func drawCard(in ctx: CGContext, size: CGSize) {
        ctx.setFillColor(NSColor(calibratedWhite: 0.34, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))

        ctx.setStrokeColor(NSColor(calibratedWhite: 0.46, alpha: 1).cgColor)
        ctx.setLineWidth(1)
        for i in 1..<3 {
            let x = size.width * CGFloat(i) / 3
            let y = size.height * CGFloat(i) / 3
            ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: size.height))
            ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: size.width, y: y))
        }
        ctx.strokePath()

        // The margin the watermark sits inside, so an operator can see that
        // "bottom right" means inset and not flush to the corner.
        let margin = size.height * 0.06
        ctx.setStrokeColor(NSColor(calibratedWhite: 0.56, alpha: 0.9).cgColor)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.stroke(CGRect(x: margin, y: margin,
                          width: size.width - margin * 2,
                          height: size.height - margin * 2))
        ctx.setLineDash(phase: 0, lengths: [])
    }
}
