import SwiftUI
import AlphaSubCore

/// Ruler-only overlay drawn transparently on top of WaveformOverlay.
/// All subtitle bars and the playhead are rendered inside WaveformDrawingView.
public struct TimelineView: View {
    let currentTime: Double
    let totalDuration: Double
    let visibleStart: Double
    let visibleDuration: Double
    let frameRate: FrameRate
    let onSeek: (Double) -> Void

    public init(
        currentTime: Double,
        totalDuration: Double,
        visibleStart: Double,
        visibleDuration: Double,
        frameRate: FrameRate = .fps25,
        onSeek: @escaping (Double) -> Void
    ) {
        self.currentTime    = currentTime
        self.totalDuration  = totalDuration
        self.visibleStart   = visibleStart
        self.visibleDuration = visibleDuration
        self.frameRate      = frameRate
        self.onSeek         = onSeek
    }

    public var body: some View {
        GeometryReader { geo in
            let pps = visibleDuration > 0 ? geo.size.width / CGFloat(visibleDuration) : 0

            Canvas { context, _ in
                guard visibleDuration > 0 else { return }
                drawRuler(ctx: context, width: geo.size.width, pps: pps)
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in onSeek(time(for: v.location.x, pps: pps)) }
                    .onEnded   { v in onSeek(time(for: v.location.x, pps: pps)) }
            )
        }
    }

    // MARK: -

    private func time(for x: CGFloat, pps: CGFloat) -> Double {
        guard pps > 0 else { return 0 }
        let t = visibleStart + Double(x / pps)
        return max(0, min(totalDuration, t))
    }

    private func drawRuler(ctx: GraphicsContext, width: CGFloat, pps: CGFloat) {
        let interval = rulerInterval(pps: pps)
        // First tick at or after visibleStart
        var t = ceil(visibleStart / interval) * interval
        while t <= visibleStart + visibleDuration {
            let x = CGFloat(t - visibleStart) * pps
            guard x >= 0, x <= width else { t += interval; continue }

            var tick = Path()
            tick.move(to:    CGPoint(x: x, y: 0))
            tick.addLine(to: CGPoint(x: x, y: 8))
            ctx.stroke(tick, with: .color(.white.opacity(0.22)), lineWidth: 0.5)

            let tc  = Timecode.fromSeconds(t, frameRate: frameRate)
            let resolved = ctx.resolve(Text(tc.smpteString)
                .font(.system(size: 8, design: .monospaced))
                .foregroundColor(.white.opacity(0.52)))
            ctx.draw(resolved, at: CGPoint(x: x, y: 15), anchor: .center)
            t += interval
        }
    }

    private func rulerInterval(pps: CGFloat) -> Double {
        let minPx: CGFloat = 80
        let spm = Double(minPx / max(pps, 0.01))
        for i: Double in [0.04, 0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600] {
            if i >= spm { return i }
        }
        return 600
    }
}
