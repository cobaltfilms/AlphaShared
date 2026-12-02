import SwiftUI
import AlphaSubCore
import AlphaSubFormats

// MARK: - The player's subtitle overlay, drawn by the shared renderer
//
// AlphaDCP had its own SwiftUI port of this — deliberately, because the
// compositor AlphaSUB uses lives in the AlphaSUB *app* target and could not be
// imported. Two implementations of one layout is two things to keep in step,
// and they did not stay in step: resizing or detaching AlphaDCP's player moved
// the cues off the position AlphaSUB puts them at.
//
// `DCPOverlayRenderer` is already the shared one — it is what burns subtitles
// into the SDI output at output resolution — and it takes exactly the geometry
// the on-screen overlay has: a canvas, a picture rect inside it, and the
// resolved lines. So the player draws through it too, and there is one layout
// again. A cue on screen, a cue on the SDI monitor and a cue in an exported
// file are now the same drawing at three resolutions.

/// Draws the cues active at `currentTime` over the picture.
///
/// The canvas is whatever the view is given and the picture rect is resolved
/// from the CPL's areas (or the display aspect), so every resize re-renders at
/// the new size rather than scaling a bitmap authored for the old one.
public struct DCPRenderedSubtitleOverlay: View {
    private let cues: [Subtitle]
    private let currentTime: Double
    private let track: Track?
    private let style: DCPOverlayStyle
    private let timeOffset: Double
    private let videoAspect: CGFloat?
    private let storedPictureSize: CGSize?
    private let activePictureSize: CGSize?

    public init(cues: [Subtitle],
                currentTime: Double,
                track: Track? = nil,
                style: DCPOverlayStyle = DCPOverlayStyle(),
                timeOffset: Double = 0,
                videoAspect: CGFloat? = nil,
                storedPictureSize: CGSize? = nil,
                activePictureSize: CGSize? = nil) {
        self.cues = cues
        self.currentTime = currentTime
        self.track = track
        self.style = style
        self.timeOffset = timeOffset
        self.videoAspect = videoAspect
        self.storedPictureSize = storedPictureSize
        self.activePictureSize = activePictureSize
    }

    /// The cues on at `time`, in order. A cue is on from its first frame and
    /// off on the frame it ends on — see `PlayerMath.isCueOn` for why neither
    /// edge is compared as bare seconds.
    static func cuesOn(_ cues: [Subtitle], at time: Double, timeOffset: Double) -> [Subtitle] {
        cues
            .filter {
                PlayerMath.isCueOn(start: $0.startTime.seconds + timeOffset,
                                   end: $0.endTime.seconds + timeOffset, at: time)
                    && !$0.plainText.isEmpty
            }
            .sorted { $0.startTime.seconds < $1.startTime.seconds }
    }

    /// The lines a player would draw right now — each positioned line of a DCP
    /// cue separately, as ST 428-7 carries them.
    private var lines: [DCPLinePosition] {
        Self.cuesOn(cues, at: currentTime, timeOffset: timeOffset)
            .flatMap { cue in
                DCPLineResolver.lines(for: cue, cuePosition: position(for: cue))
            }
    }

    /// The cue's effective position: its own when it carries one, else the
    /// track's default — the same resolution the editor and the exporters use.
    private func position(for cue: Subtitle) -> DCPResolvedPosition {
        if let track {
            let p = track.effectivePosition(for: cue)
            return DCPResolvedPosition(vertical: p.vertical,
                                       horizontal: p.horizontal,
                                       alignment: p.alignment)
        }
        return DCPResolvedPosition(vertical: cue.verticalPosition,
                                   horizontal: cue.horizontalPosition,
                                   alignment: cue.alignment)
    }

    public var body: some View {
        GeometryReader { geo in
            let picture = DCPOverlayGeometry.pictureRect(in: geo.size,
                                                         storedPictureSize: storedPictureSize,
                                                         activePictureSize: activePictureSize,
                                                         videoAspect: videoAspect)
            // Rendered at the view's backing size so text stays crisp on a
            // Retina display and at any window size — the canvas IS the view,
            // never a fixed reference raster scaled up afterwards.
            if let image = DCPOverlayRenderer.render(lines: lines,
                                                     style: style,
                                                     canvasSize: geo.size,
                                                     pictureRect: picture) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .allowsHitTesting(false)
    }
}
