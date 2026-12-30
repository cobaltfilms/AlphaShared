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

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> DCPPictureNSView {
        let view = DCPPictureNSView()
        // Each host (main / fullscreen / detached) gets its own layer, all fed
        // by the player's single off-main loop. externalClock is set by the
        // view model (live AVPlayer time, thread-safe).
        context.coordinator.show(player, in: view, background: viewerGuides.background.nsColor)
        return view
    }

    public func updateNSView(_ nsView: DCPPictureNSView, context: Context) {
        // SwiftUI keeps this view when only `player` has changed — a reel was
        // deleted, another CPL or another project was loaded — and a view
        // that went on showing the layer it was made with showed the OLD
        // player, which nothing drives any more: the cut on screen stayed the
        // one before the edit while the timecode and the timeline moved on.
        // AlphaDCP worked around it by giving the view the player's identity;
        // the host follows its player itself, so no caller has to know.
        context.coordinator.show(player, in: nsView, background: viewerGuides.background.nsColor)
        nsView.setBackground(viewerGuides.background.nsColor)
    }

    public static func dismantleNSView(_ nsView: DCPPictureNSView, coordinator: Coordinator) {
        MainActor.assumeIsolated { coordinator.detach(from: nsView) }
    }

    /// The player a host view is showing, and the layer of it the view holds.
    @MainActor
    public final class Coordinator {
        private(set) var player: DCPPlayer?
        private(set) var layer: AVSampleBufferDisplayLayer?

        nonisolated init() {}

        /// Make `view` show `player`. Nothing happens when it already does;
        /// otherwise the layer of the player it showed is handed back and one
        /// of the new player takes its place.
        func show(_ player: DCPPlayer, in view: DCPPictureNSView, background: NSColor) {
            guard self.player !== player else { return }
            detach(from: view)
            let layer = player.addLayer()
            self.player = player
            self.layer = layer
            // The viewer's size in device pixels, so a parked frame can be
            // shown at the resolution of the screen it is on (GitHub issue
            // cobaltfilms/AlphaSub#42). Set before the layer is hosted: a view
            // already in a window reports its size as it takes the layer.
            view.onBackingSizeChange = { [weak player, weak layer] size in
                guard let player, let layer else { return }
                player.setViewportPixelSize(size, for: layer)
            }
            view.host(layer: layer, background: background)
        }

        /// Hand the layer back to its player and take it out of `view`.
        func detach(from view: DCPPictureNSView) {
            if let layer {
                player?.removeLayer(layer)
                view.unhost(layer)
            }
            layer = nil
            player = nil
        }
    }
}

/// A layer-backed view that keeps the sample-buffer display layer sized to it.
public final class DCPPictureNSView: NSView {
    private weak var sampleLayer: AVSampleBufferDisplayLayer?
    /// Called with the view's size in device pixels whenever it changes:
    /// a resize, or a move to a screen of another backing scale factor.
    var onBackingSizeChange: (@MainActor (CGSize) -> Void)?
    private var reportedBackingSize: CGSize = .zero

    func host(layer: AVSampleBufferDisplayLayer, background: NSColor = .black) {
        wantsLayer = true
        layer.frame = bounds
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = background.cgColor
        self.layer?.backgroundColor = background.cgColor
        self.layer?.addSublayer(layer)
        sampleLayer = layer
        // A layer of another player has been told nothing about this viewer.
        reportedBackingSize = .zero
        reportBackingSize()
    }

    /// Take `layer` out of the view — its player is no longer the one shown.
    func unhost(_ layer: AVSampleBufferDisplayLayer) {
        layer.removeFromSuperlayer()
        if sampleLayer === layer { sampleLayer = nil }
        onBackingSizeChange = nil
    }

    /// The layer on screen. Test hook.
    var hostedLayerForTesting: AVSampleBufferDisplayLayer? { sampleLayer }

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
        reportBackingSize()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reportBackingSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportBackingSize()
    }

    private func reportBackingSize() {
        guard window != nil else { return }
        let size = convertToBacking(bounds).size
        guard size != reportedBackingSize else { return }
        reportedBackingSize = size
        onBackingSizeChange?(size)
    }
}
