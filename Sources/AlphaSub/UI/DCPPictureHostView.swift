import SwiftUI
import AppKit
import AVFoundation
import AlphaSubVideo
import AlphaSubDCPPlayback

// MARK: - DCP picture host (Grok real-time playback)
//
// Hosts a DCPPlayer's AVSampleBufferDisplayLayer inside the video area, in
// FOLLOWER mode: the picture tracks the app's PlaybackEngine (which is playing
// the DCP's extracted WAV), so scrubbing, JKL, play/pause and subtitle sync all
// come "for free" from the existing engine — this view only shows the decoded
// frame for the engine's current time. Swapped in for VideoPlayerNSView when
// `document.dcpPicture` is set.

public struct DCPPictureHostView: NSViewRepresentable {
    let player: DCPPlayer
    @ObservedObject var engine: PlaybackEngine
    /// The viewer background, observed so the letterbox follows it live.
    ///
    /// The letterbox belongs to THIS layer, not to the SwiftUI view behind it:
    /// the sample layer fills the host and aspect-fits the picture inside
    /// itself, painting the rest with its own background colour. That colour
    /// was hardcoded black, so setting a grey viewer background greyed the area
    /// around the player and left the bars beside the picture black — which is
    /// the one place the setting exists to change.
    @ObservedObject private var viewerGuides = ViewerGuideSettings.shared

    public init(player: DCPPlayer, engine: PlaybackEngine) {
        self.player = player
        self.engine = engine
    }

    public func makeCoordinator() -> Coordinator { Coordinator(player: player) }

    public func makeNSView(context: Context) -> DCPPictureNSView {
        let view = DCPPictureNSView()
        // Each host (main / fullscreen / detached) gets its own layer, all fed
        // by the player's single off-main loop. externalClock is set by the
        // view model (live AVPlayer time, thread-safe).
        let layer = player.addLayer()
        context.coordinator.layer = layer
        view.host(layer: layer, background: viewerGuides.background.nsColor)
        return view
    }

    public func updateNSView(_ nsView: DCPPictureNSView, context: Context) {
        nsView.setBackground(viewerGuides.background.nsColor)
    }

    public static func dismantleNSView(_ nsView: DCPPictureNSView, coordinator: Coordinator) {
        MainActor.assumeIsolated {
            if let layer = coordinator.layer { coordinator.player.removeLayer(layer) }
        }
    }

    public final class Coordinator {
        let player: DCPPlayer
        var layer: AVSampleBufferDisplayLayer?
        init(player: DCPPlayer) { self.player = player }
    }
}

/// A layer-backed view that keeps the sample-buffer display layer sized to it.
public final class DCPPictureNSView: NSView {
    private weak var sampleLayer: AVSampleBufferDisplayLayer?

    func host(layer: AVSampleBufferDisplayLayer, background: NSColor = .black) {
        wantsLayer = true
        layer.frame = bounds
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = background.cgColor
        self.layer?.backgroundColor = background.cgColor
        self.layer?.addSublayer(layer)
        sampleLayer = layer
    }

    /// Follows the viewer setting while the picture is on screen — the layer
    /// is what paints the bars either side of an aspect-fitted frame.
    func setBackground(_ color: NSColor) {
        guard sampleLayer?.backgroundColor != color.cgColor else { return }
        sampleLayer?.backgroundColor = color.cgColor
        layer?.backgroundColor = color.cgColor
    }

    public override func layout() {
        super.layout()
        sampleLayer?.frame = bounds
    }
}
