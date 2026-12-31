import Foundation
import CoreVideo
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubDCPPlayback
import AlphaSubRender
import AlphaSubColor

// MARK: - DCP direct-decode export source (arm64 + Grok)
//
// Bridges the real-time DCP picture engine (`DCPFrameSource` from
// `AlphaSubDCPPlayback`) into the offline render pipeline as a
// `DCPExportSource`. On Apple Silicon this lets the export engine decode
// JPEG2000 directly — the same Grok path real-time playback uses — instead of
// building the 720p H.264 viewing proxy first. Multi-reel packages work
// natively (DCPFrameSource concatenates reels); encrypted packages decrypt
// frame-by-frame via the resolved content keys.
//
// The adapter is constructed off-main by the export model and is Sendable, so
// it can cross actor boundaries safely. Frame decode runs on the DCPFrameSource
// actor's detached tasks; this adapter just awaits them.
//
// It lives in its own target rather than in either app because BOTH export
// video from a DCP now, and nothing in it is specific to either: it takes a
// composition and content keys and hands back frames. It cannot live in
// AlphaSubRender, which deliberately does not depend on the playback engine so
// that Render stays DCP-neutral — hence a small target that depends on both.

public struct DCPExportSourceAdapter: DCPExportSource {
    public let audioURL: URL?
    public let sourceSize: CGSize
    public let frameCount: Int
    public let fps: Double
    public let colorSpace: ColorSpace
    private let source: DCPFrameSource

    /// `colorSpace` is the display space the DCP's X'Y'Z' is converted into on
    /// the way out. It comes from the export preset, so a theatrical
    /// deliverable can stay in DCI P3 while a web one lands in Rec.709 —
    /// previously every export was Rec.709 whether or not that was wanted.
    ///
    /// `colorRange` is the code-value window the result is encoded into. Full
    /// range (0–255) is right for a file that will be viewed on a computer;
    /// broadcast and most NLE round-trips expect legal/video range (16–235),
    /// and handing one a full-range file is what makes blacks crush and
    /// highlights clip on the way back in.
    public init(composition: DCPComposition, contentKeys: [UUID: Data],
                colorSpace: ColorSpace = .rec709,
                colorAdaptation: ChromaticAdaptation = .bradford,
                colorRange: ColorRange = .full,
                audio: URL? = nil) async throws {
        // Collect every reel's picture asset (URL + key + the reel's window) —
        // the same entry list each app's real-time player builds when it starts
        // DCP playback. The window matters here too: a render that ran the whole
        // MXF would be longer than the composition and would drift away from the
        // audio it is muxed with, reel by reel.
        let entries: [(url: URL, key: Data?, entryPoint: Int, duration: Int)] =
            composition.reels.compactMap { reel -> (URL, Data?, Int, Int)? in
                guard let pic = reel.picture, let path = pic.filePath else { return nil }
                let key = pic.keyID.flatMap { contentKeys[$0] }
                return (URL(fileURLWithPath: path), key, pic.entryPoint, reel.durationEditUnits)
            }
        guard !entries.isEmpty else {
            throw DCPExportAdapterError.noPicture
        }

        // Full resolution for offline render (no reduce level — quality
        // matters for a deliverable, unlike real-time preview). Concurrency
        // uses the same cap as playback, NOT "every core": each in-flight
        // decode blocks its Swift-concurrency pool thread for the whole
        // grk_decompress subprocess, and at all-cores the pool saturates —
        // AVFoundation's reader/writer machinery then can't get scheduled and
        // the export wedges with zero CPU (2026-08-17). The reserve keeps
        // CoreMedia and GCD moving while the gate is full.
        let segments: [DCPFrameSource.PictureSegment] = try entries.map { entry in
            DCPFrameSource.PictureSegment(
                reader: try MXFPictureReader(url: entry.url, pictureKey: entry.key),
                pictureKey: entry.key,
                entryPoint: entry.entryPoint,
                duration: entry.duration > 0 ? entry.duration : nil)
        }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let src = try DCPFrameSource(segments: segments,
                                     decoder: GrokDecoder(qualityOfService: .userInitiated),
                                     reduceLevel: 0,
                                     cacheCapacity: max(16, cores * 2),
                                     maxConcurrentDecodes: DCPFrameSource.defaultConcurrency,
                                     treatment: .init(target: colorSpace,
                                                      adaptation: colorAdaptation,
                                                      range: colorRange))
        let firstFrame = try await src.frame(at: 0)
        self.source = src
        self.colorSpace = colorSpace
        self.frameCount = await src.frameCount
        self.fps = composition.editRate
        self.sourceSize = CGSize(width: firstFrame.width, height: firstFrame.height)
        // Audio: the already-extracted WAV (cached from the open flow) — exports
        // need it for the encoder's audio input. nil for a picture-only DCP.
        // `audio` is the caller's choice of another WAV: the six discrete
        // channels of a 5.1 instead of the monitoring fold-down.
        self.audioURL = audio ?? DCPMediaExtractor.cachedAudioURL(for: composition)
    }

    public func frame(at index: Int) async throws -> CVPixelBuffer {
        let display = try await source.frame(at: index)
        return display.pixelBuffer
    }
}

public enum DCPExportAdapterError: LocalizedError {
    case noPicture

    public var errorDescription: String? {
        switch self {
        case .noPicture:
            return String(localized: "This DCP has no picture asset, so it can't be exported as video.")
        }
    }
}