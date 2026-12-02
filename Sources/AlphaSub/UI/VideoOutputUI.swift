import SwiftUI

// Shared video-output UI for both applications.
//
// AlphaSUB and AlphaDCP drive the same card through the same bridge, so the
// operator-facing parts of that — the warnings, the stats panel — are written
// once here rather than twice in two app targets that would drift apart. These
// views take plain values, not controller objects: the two controllers are
// separate types with the same job, and a view that insists on one of them
// cannot be shared.

/// States plainly that the output mode and the material disagree about frame
/// rate, and what that does.
///
/// Worth the space it takes: a card consuming frames faster (or slower) than
/// they are supplied drains or backs up its queue steadily, and the symptom —
/// picture drifting behind sound — reads as buffering, latency, or a slow
/// decoder. It cost a day on 2026-08-11 before anyone compared the two numbers,
/// which is why this names both rather than saying "mismatch".
public struct DeckLinkRateMismatchNotice: View {
    private let sourceFPS: Double
    private let outputFPS: Double
    private let noExactModeAvailable: Bool

    public init(sourceFPS: Double, outputFPS: Double, noExactModeAvailable: Bool) {
        self.sourceFPS = sourceFPS
        self.outputFPS = outputFPS
        self.noExactModeAvailable = noExactModeAvailable
    }

    private static func rate(_ fps: Double) -> String {
        fps.rounded() == fps ? String(format: "%.0f", fps) : String(format: "%.2f", fps)
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("The output mode runs at \(Self.rate(outputFPS)) fps; the material is \(Self.rate(sourceFPS)) fps.")
                    .fontWeight(.medium)
                Text(noExactModeAvailable
                     ? String(localized: "This device offers no mode at \(Self.rate(sourceFPS)) fps. The picture will drift against the sound for as long as it plays — use a device or connection that supports the rate.")
                     : String(localized: "The picture will drift against the sound for as long as it plays. Choose a mode at \(Self.rate(sourceFPS)) fps."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
