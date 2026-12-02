import Foundation
import CoreVideo
import CoreMedia
import AlphaSubColor

// MARK: - DCP direct-decode source protocol
//
// On Apple Silicon the export engine decodes the DCP's JPEG2000 picture
// directly (via the Grok `DCPFrameSource`) instead of building the 720p H.264
// viewing proxy first. `AlphaSubRender` is the render layer and
// deliberately does NOT depend on `AlphaSubDCPPlayback` (the DCP code and the
// AGPL-bundled Grok binary live there), so the engine
// consumes any source conforming to this protocol. The concrete adapter
// lives in `AlphaSubApp`.
//
// The source is fed frame-by-frame into the same `OverlayComposer` + sink
// pipeline as the `AVAssetReader` path; audio is read from the extracted WAV
// (`audioURL`) by the sink exactly as it would be for a regular file export.

public protocol DCPExportSource: Sendable {
    /// The audio WAV that feeds the encoder's audio input (already extracted
    /// from the DCP's sound MXFs). May be nil for a picture-only composition.
    var audioURL: URL? { get }
    /// Display size of the decoded picture, in pixels (after any reduce level).
    var sourceSize: CGSize { get }
    /// Total frames across every reel (the engine iterates 0..<frameCount).
    var frameCount: Int { get }
    /// Frame rate of the composition (e.g. 24, 23.976). Drives PTS and the
    /// output FPS when the preset matches the source.
    var fps: Double { get }

    /// The display space the source's frames arrive in. The DCP's own X'Y'Z'
    /// has to be converted into *something* before it can be encoded, and the
    /// engine needs to know into what so it can tag the output truthfully —
    /// this used to be hard-coded to Rec.709 at both ends and agreed only by
    /// convention.
    var colorSpace: ColorSpace { get }

    /// Decodes frame `index` to a 32-BGRA `CVPixelBuffer`, already converted
    /// out of X'Y'Z' into `colorSpace` by the DCP playback layer. The engine
    /// calls this serially from a background queue. Throws on decode failure.
    /// Indices are 0..<frameCount in composition (reel-concatenated) order.
    func frame(at index: Int) async throws -> CVPixelBuffer
}