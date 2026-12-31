import Foundation
import AVFoundation
import CoreImage
import AlphaSubCore
import AlphaSubVideo
import AlphaSubFormats

// MARK: - Video export engine
//
// Offline render pipeline:
//
//   AVAssetReader (BGRA) ─▶ SubtitleOverlayProvider (Core Text, cached)
//                        ─▶ OverlayComposer (CoreImage blend + geometry)
//                        ─▶ NativeAssetWriterSink (AVAssetWriter: ProRes/H.264/HEVC)
//                           or FFmpegPipeSink (rawvideo pipe: DNxHD/DNxHR)
//
// plus stream-copy mux passes (FFmpegMuxer) for Matroska multi-track output
// and mov_text soft subs. The realtime ancestor of the frame pipeline is the
// DeckLink output path (PlaybackEngine frame tap → DeckLinkOutputController
// → bridge); here the reader replaces the tap and the sinks replace the SDI
// card, so exports are deterministic and faster than realtime.

public final class VideoExportEngine {

    public init() {}

    private enum Route {
        case native      // AVAssetWriter
        case ffmpegPipe  // DNxHD/DNxHR via rawvideo pipe
        case copyOnly    // no decode: stream-copy mux (MKV archival)
    }

    private func route(for preset: ExportPreset) -> Route {
        if preset.copyVideo { return .copyOnly }
        switch preset.video.codec {
        case .dnxHD, .dnxHR: return .ffmpegPipe
        // AVFoundation rejects 4444 XQ ("ap4x") — encoded by ffmpeg's LGPL
        // prores_ks instead (profile 5).
        case .proRes4444XQ: return .ffmpegPipe
        default: return .native
        }
    }

    /// Renders one job. Progress lands on an arbitrary queue; the caller hops
    /// to the main actor for UI. Cancel by cancelling the surrounding Task —
    /// partial output files are deleted.
    public func run(_ job: VideoExportJob,
                    progress: @escaping (ExportProgress) -> Void) async throws {
        progress(ExportProgress(phase: .preparing, fraction: 0, fps: 0, framesWritten: 0, totalFrames: 0))
        let preset = job.preset

        // Direct DCP decode path (arm64 + Grok): decode JPEG2000 frame-by-frame
        // instead of building the 720p proxy first. Mirrors `renderPass` but
        // pulls frames from `DCPExportSource` instead of AVAssetReader. Audio
        // comes from the extracted WAV via the sink's existing audio input.
        if let dcpSource = job.dcpSource {
            try await runDCP(job: job, source: dcpSource, progress: progress)
            return
        }

        // MKV needs a mux pass after (or instead of) encoding.
        let wantsMKV = preset.container == .mkv
        var wantsMovText = false
        if case .soft(.movText) = preset.subtitleDefault { wantsMovText = true }

        switch route(for: preset) {
        case .copyOnly:
            guard wantsMKV else {
                throw VideoExportError.writerFailed("copy-video presets require the MKV container")
            }
            progress(ExportProgress(phase: .encoding, fraction: 0.3, fps: 0, framesWritten: 0, totalFrames: 0))
            try muxIntoMKV(job: job, videoURL: job.sourceURL)

        case .native, .ffmpegPipe:
            // Encode to the final URL, or to a temp MOV when MKV muxing follows.
            let stageAURL: URL
            if wantsMKV {
                stageAURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("alphasub-stagea-\(job.id.uuidString).mov")
            } else {
                stageAURL = job.outputURL
            }
            do {
                try await renderPass(job: job, to: stageAURL, progress: progress)
                if wantsMKV {
                    progress(ExportProgress(phase: .finishing, fraction: 0.95, fps: 0,
                                            framesWritten: 0, totalFrames: 0))
                    try muxIntoMKV(job: job, videoURL: stageAURL)
                    try? FileManager.default.removeItem(at: stageAURL)
                } else if wantsMovText, let track = job.softSubTracks.first ?? job.burnInTrack {
                    progress(ExportProgress(phase: .finishing, fraction: 0.95, fps: 0,
                                            framesWritten: 0, totalFrames: 0))
                    try addMovTextTrack(track, to: job.outputURL)
                }
            } catch {
                if wantsMKV { try? FileManager.default.removeItem(at: stageAURL) }
                try? FileManager.default.removeItem(at: job.outputURL)
                throw error
            }
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: job.outputURL)
            throw VideoExportError.cancelled
        }
        progress(ExportProgress(phase: .finishing, fraction: 1, fps: 0,
                                framesWritten: 0, totalFrames: 0))
    }

    // MARK: - Decode → compose → encode pass

    private func renderPass(job: VideoExportJob, to outputURL: URL,
                            progress: @escaping (ExportProgress) -> Void) async throws {
        let asset = AVURLAsset(url: job.sourceURL)
        guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.noVideoTrack
        }
        let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first

        let (naturalSize, preferredTransform, nominalFPS) = try await load(videoTrack)
        let duration = try await asset.load(.duration)

        // Display size after the track's preferred transform (rotation).
        let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let sourceSize = CGSize(width: abs(displayRect.width), height: abs(displayRect.height))

        // Output raster + frame geometry from the preset.
        let outputSize: CGSize
        switch job.preset.raster {
        case .matchSource: outputSize = sourceSize
        case .fixed(let w, let h): outputSize = CGSize(width: w, height: h)
        }
        let composer = OverlayComposer(source: sourceSize, output: outputSize,
                                       fillMode: job.preset.verticalFill, pan: job.panOffset)

        // Frame-rate rule: integer decimation only (60→30, 50→25) — never resample.
        var keepEvery = 1
        if case .capAt(let cap) = job.preset.fps, nominalFPS > cap + 0.01 {
            let ratio = nominalFPS / cap
            if abs(ratio.rounded() - ratio) < 0.01 { keepEvery = Int(ratio.rounded()) }
        }
        let outputFPS = nominalFPS / Double(keepEvery)
        let totalFrames = max(Int((duration.seconds * outputFPS).rounded()), 1)

        // Reader
        guard let reader = try? AVAssetReader(asset: asset) else {
            throw VideoExportError.sourceUnreadable(job.sourceURL.lastPathComponent)
        }
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw VideoExportError.sourceUnreadable("video track not decodable")
        }
        reader.add(videoOutput)

        // Overlay machinery. Subtitles are laid out inside the picture rect,
        // not the letterbox bars (same rule as DeckLink output).
        let overlayProvider = SubtitleOverlayProvider(
            job: job,
            pixelSize: outputSize,
            naturalSize: sourceSize,
            activePictureRect: composer.isIdentity ? nil : composer.pictureRect)
        let wantsBurnIn = job.preset.subtitleDefault == .burnIn && job.burnInTrack != nil

        // BITC: counts SOURCE frames from the source's embedded start TC (or
        // the user override), so the window matches the master frame-for-frame.
        var bitcRenderer: TimecodeBurnRenderer?
        if let bitcOptions = job.bitc {
            let probe = try? await VideoProbe.shared.probe(url: job.sourceURL)
            let rate = probe?.frameRate ?? .fps25
            let start = bitcOptions.startTimecode
                ?? probe?.startTimecode
                ?? Timecode(totalFrames: 0, frameRate: rate)
            bitcRenderer = TimecodeBurnRenderer(startTimecode: start,
                                                outputSize: outputSize,
                                                position: bitcOptions.position)
        }
        let watermarkOverlay = job.watermark.flatMap {
            WatermarkRenderer.overlay(options: $0, outputSize: outputSize)
        }

        var stagedJob = job
        stagedJob.outputURL = outputURL

        let startWallClock = Date()

        if route(for: job.preset) == .ffmpegPipe {
            let sink = try FFmpegPipeSink(job: stagedJob, outputSize: outputSize,
                                          fps: outputFPS, hasAudio: audioTrack != nil)
            guard reader.startReading() else {
                throw VideoExportError.sourceUnreadable(reader.error?.localizedDescription ?? "startReading failed")
            }
            try sink.start()
            do {
                try await withTaskCancellationHandler {
                    try await pumpToPipe(reader: reader, videoOutput: videoOutput, sink: sink,
                                         composer: composer,
                                         overlayProvider: wantsBurnIn ? overlayProvider : nil,
                                         bitcRenderer: bitcRenderer, watermarkOverlay: watermarkOverlay,
                                         keepEvery: keepEvery, totalFrames: totalFrames,
                                         startWallClock: startWallClock, progress: progress)
                    try sink.finish()
                } onCancel: {
                    reader.cancelReading()
                    sink.cancel()
                }
            } catch {
                sink.cancel()
                try? FileManager.default.removeItem(at: outputURL)
                throw Task.isCancelled ? VideoExportError.cancelled : error
            }
            return
        }

        // Native AVAssetWriter path.
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            out.alwaysCopiesSampleData = false
            if reader.canAdd(out) { reader.add(out); audioOutput = out }
        }

        let sink = try NativeAssetWriterSink(job: stagedJob, outputSize: outputSize,
                                             fps: outputFPS, hasAudio: audioOutput != nil,
                                             sourceColorProperties: try? await colorProperties(of: videoTrack))

        // c608 closed-caption schedule (QuickTime QC deliverables).
        var captionAuthor: CEA608TrackAuthor?
        if let captionTrack = job.captionTrack, sink.captionInput != nil {
            captionAuthor = CEA608TrackAuthor(track: captionTrack, fps: outputFPS,
                                              totalFrames: totalFrames,
                                              timecodeOffset: job.timecodeOffset)
        }

        guard reader.startReading() else {
            throw VideoExportError.sourceUnreadable(reader.error?.localizedDescription ?? "startReading failed")
        }
        try sink.start(at: .zero)

        do {
            try await withTaskCancellationHandler {
                try await pump(reader: reader, videoOutput: videoOutput, audioOutput: audioOutput,
                               sink: sink, composer: composer,
                               overlayProvider: wantsBurnIn ? overlayProvider : nil,
                               bitcRenderer: bitcRenderer, watermarkOverlay: watermarkOverlay,
                               captionAuthor: captionAuthor,
                               keepEvery: keepEvery, totalFrames: totalFrames,
                               startWallClock: startWallClock, progress: progress)
                progress(ExportProgress(phase: .finishing, fraction: 0.99, fps: 0,
                                        framesWritten: totalFrames, totalFrames: totalFrames))
                try await sink.finish()
            } onCancel: {
                reader.cancelReading()
            }
        } catch {
            sink.cancel()
            try? FileManager.default.removeItem(at: outputURL)
            throw Task.isCancelled ? VideoExportError.cancelled : error
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: outputURL)
            throw VideoExportError.cancelled
        }
    }

    // MARK: - DCP direct-decode pass

    /// Renders a job from a `DCPExportSource` (arm64 + Grok path). Mirrors
    /// `renderPass` but iterates the source frame-by-frame instead of opening
    /// `sourceURL` with AVAssetReader. Audio is read from `source.audioURL`
    /// by the sink's existing audio input (FFmpegPipeSink reads it from
    /// `job.sourceURL`, so we set that to the WAV for the pipe path; the
    /// native path opens its own AVAssetReader on the WAV).
    private func runDCP(job: VideoExportJob,
                        source: DCPExportSource,
                        progress: @escaping (ExportProgress) -> Void) async throws {
        let preset = job.preset
        let wantsMKV = preset.container == .mkv
        var wantsMovText = false
        if case .soft(.movText) = preset.subtitleDefault { wantsMovText = true }

        let sourceSize = source.sourceSize
        let outputSize: CGSize
        switch preset.raster {
        case .matchSource: outputSize = sourceSize
        case .fixed(let w, let h): outputSize = CGSize(width: w, height: h)
        }
        let composer = OverlayComposer(source: sourceSize, output: outputSize,
                                        fillMode: preset.verticalFill, pan: job.panOffset)

        let nominalFPS = source.fps
        var keepEvery = 1
        if case .capAt(let cap) = preset.fps, nominalFPS > cap + 0.01 {
            let ratio = nominalFPS / cap
            if abs(ratio.rounded() - ratio) < 0.01 { keepEvery = Int(ratio.rounded()) }
        }
        let outputFPS = nominalFPS / Double(keepEvery)
        let totalFrames = source.frameCount

        let overlayProvider = SubtitleOverlayProvider(
            job: job,
            pixelSize: outputSize,
            naturalSize: sourceSize,
            activePictureRect: composer.isIdentity ? nil : composer.pictureRect)
        let wantsBurnIn = preset.subtitleDefault == .burnIn && job.burnInTrack != nil

        // BITC: the DCP has no embedded timecode track to probe, so fall back
        // to the composition's frame rate (matching the picture) and a zero
        // start unless the user overrode one.
        var bitcRenderer: TimecodeBurnRenderer?
        if let bitcOptions = job.bitc {
            let rate = FrameRate.allCases.min {
                abs($0.value - nominalFPS) < abs($1.value - nominalFPS)
            } ?? .fps24
            let start = bitcOptions.startTimecode
                ?? Timecode(totalFrames: 0, frameRate: rate)
            bitcRenderer = TimecodeBurnRenderer(startTimecode: start,
                                                outputSize: outputSize,
                                                position: bitcOptions.position)
        }
        let watermarkOverlay = job.watermark.flatMap {
            WatermarkRenderer.overlay(options: $0, outputSize: outputSize)
        }

        // Audio: the extracted WAV drives the sink. FFmpegPipeSink reads it
        // from `job.sourceURL`; the native path opens its own reader. The
        // caller (VideoExportModel) already points `job.sourceURL` at the WAV.
        let hasAudio = source.audioURL != nil
        let audioAsset = source.audioURL.map { AVURLAsset(url: $0) }
        let audioTrack = try? await audioAsset?.loadTracks(withMediaType: .audio).first
        // The WAV decides how many channels the file carries: two for the
        // fold-down, six for the DCP's 5.1 kept as it is. Six go out as PCM
        // only — the ffmpeg sink copies the WAV's channels as they come, the
        // native one is told below.
        var surround = false
        if case .aac = preset.audio {} else {
            surround = await SurroundAudio.channelCount(of: audioTrack) == 6
        }

        let startWallClock = Date()

        // Stage A: encode to the final URL, or a temp MOV when MKV muxing follows.
        let stageAURL: URL
        if wantsMKV {
            stageAURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("alphasub-stagea-\(job.id.uuidString).mov")
        } else {
            stageAURL = job.outputURL
        }

        var stagedJob = job
        stagedJob.outputURL = stageAURL
        // FFmpegPipeSink reads audio from job.sourceURL — make sure it points
        // at the WAV (the model may have set it to the proxy for the legacy
        // path; for the direct path we want the WAV).
        if let wav = source.audioURL { stagedJob.sourceURL = wav }

        do {
            if route(for: preset) == .ffmpegPipe {
                let sink = try FFmpegPipeSink(job: stagedJob, outputSize: outputSize,
                                              fps: outputFPS, hasAudio: hasAudio)
                try sink.start()
                let frameProvider = DCPFrameProvider(source: source, keepEvery: keepEvery,
                                                      totalFrames: totalFrames,
                                                      overlayProvider: wantsBurnIn ? overlayProvider : nil,
                                                      bitcRenderer: bitcRenderer,
                                                      watermarkOverlay: watermarkOverlay,
                                                      composer: composer,
                                                      fps: source.fps)
                frameProvider.startPrefetch()
                try await withTaskCancellationHandler {
                    try await pumpDCPToPipe(frameProvider: frameProvider, sink: sink,
                                           keepEvery: keepEvery, totalFrames: totalFrames,
                                           startWallClock: startWallClock, progress: progress)
                    try sink.finish()
                } onCancel: {
                    sink.cancel()
                    frameProvider.cancel()
                }
            } else {
                // Open the WAV with AVAssetReader for the native path's audio
                // input (mirrors renderPass). The picture comes from `source`.
                var audioOutput: AVAssetReaderTrackOutput?
                var audioReader: AVAssetReader?
                if let audioTrack, let asset = audioAsset,
                   let reader = try? AVAssetReader(asset: asset) {
                    var readerSettings: [String: Any] = [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVSampleRateKey: 48_000,
                        AVNumberOfChannelsKey: surround ? 6 : 2,
                        AVLinearPCMBitDepthKey: 32,
                        AVLinearPCMIsFloatKey: true,
                        AVLinearPCMIsBigEndianKey: false,
                        AVLinearPCMIsNonInterleaved: false,
                    ]
                    if surround { readerSettings[AVChannelLayoutKey] = SurroundAudio.fivePointOneLayout }
                    let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: readerSettings)
                    out.alwaysCopiesSampleData = false
                    if reader.canAdd(out) { reader.add(out); audioOutput = out; audioReader = reader }
                }
                // A sound that is there and cannot be opened used to give a
                // file with no sound, and a 5.1 whose width could not be read
                // a two-channel one — each without a word, a master included.
                if hasAudio, audioOutput == nil {
                    throw VideoExportError.soundUnreadable(nil)
                }
                if job.dcpSound == .surround51, hasAudio, !surround {
                    throw VideoExportError.soundUnreadable(nil)
                }

                // DCP picture carries no source colour tags to propagate: the
                // X'Y'Z' was converted on the way out of the decoder, so what
                // the file must declare is the space it was converted INTO.
                let sink = try NativeAssetWriterSink(job: stagedJob, outputSize: outputSize,
                                                     fps: outputFPS, hasAudio: audioOutput != nil,
                                                     audioChannels: surround ? 6 : 2,
                                                     sourceColorProperties: nil,
                                                     outputColorSpace: source.colorSpace)

                var captionAuthor: CEA608TrackAuthor?
                if let captionTrack = job.captionTrack, sink.captionInput != nil {
                    captionAuthor = CEA608TrackAuthor(track: captionTrack, fps: outputFPS,
                                                      totalFrames: totalFrames,
                                                      timecodeOffset: job.timecodeOffset)
                }

                if let audioReader, !audioReader.startReading() {
                    throw VideoExportError.sourceUnreadable(
                        audioReader.error?.localizedDescription ?? "audio startReading failed")
                }
                try sink.start(at: .zero)

                let frameProvider = DCPFrameProvider(source: source, keepEvery: keepEvery,
                                                      totalFrames: totalFrames,
                                                      overlayProvider: wantsBurnIn ? overlayProvider : nil,
                                                      bitcRenderer: bitcRenderer,
                                                      watermarkOverlay: watermarkOverlay,
                                                      composer: composer,
                                                      fps: source.fps)
                try await withTaskCancellationHandler {
                    try await pumpDCPNative(source: source,
                                           frameProvider: frameProvider,
                                           audioOutput: audioOutput,
                                           audioReader: audioReader,
                                           sink: sink,
                                           captionAuthor: captionAuthor,
                                           keepEvery: keepEvery, totalFrames: totalFrames,
                                           startWallClock: startWallClock, progress: progress)
                    progress(ExportProgress(phase: .finishing, fraction: 0.99, fps: 0,
                                            framesWritten: totalFrames, totalFrames: totalFrames))
                    try await sink.finish()
                } onCancel: {
                    audioReader?.cancelReading()
                    frameProvider.cancel()
                }
            }

            if wantsMKV {
                progress(ExportProgress(phase: .finishing, fraction: 0.95, fps: 0,
                                        framesWritten: 0, totalFrames: 0))
                try muxIntoMKV(job: job, videoURL: stageAURL)
                try? FileManager.default.removeItem(at: stageAURL)
            } else if wantsMovText, let track = job.softSubTracks.first ?? job.burnInTrack {
                progress(ExportProgress(phase: .finishing, fraction: 0.95, fps: 0,
                                        framesWritten: 0, totalFrames: 0))
                try addMovTextTrack(track, to: job.outputURL)
            }
        } catch {
            if wantsMKV { try? FileManager.default.removeItem(at: stageAURL) }
            try? FileManager.default.removeItem(at: job.outputURL)
            throw Task.isCancelled ? VideoExportError.cancelled : error
        }

        if Task.isCancelled {
            try? FileManager.default.removeItem(at: job.outputURL)
            throw VideoExportError.cancelled
        }
        progress(ExportProgress(phase: .finishing, fraction: 1, fps: 0,
                                framesWritten: 0, totalFrames: 0))
    }

    // MARK: - DCP frame pumps

    /// Sequential frame pump for the ffmpeg pipe sink. The provider decodes
    /// frames in parallel ahead of demand; this loop just pulls composed
    /// frames and blocks on the stdin write to ffmpeg — natural backpressure.
    private func pumpDCPToPipe(frameProvider: DCPFrameProvider,
                              sink: FFmpegPipeSink,
                              keepEvery: Int,
                              totalFrames: Int,
                              startWallClock: Date,
                              progress: @escaping (ExportProgress) -> Void) async throws {
        var written = 0
        while let next = frameProvider.next() {
            try Task.checkCancellation()
            if let err = next.error { throw err }
            guard let buffer = next.buffer else { continue }
            try sink.append(buffer)
            written += 1
            if written % 25 == 0 {
                let elapsed = max(Date().timeIntervalSince(startWallClock), 0.001)
                progress(ExportProgress(
                    phase: .encoding,
                    fraction: min(Double(written) / Double(totalFrames), 0.94),
                    fps: Double(written) / elapsed,
                    framesWritten: written,
                    totalFrames: totalFrames))
            }
        }
    }

    /// Drives the native AVAssetWriter sink with frames from the DCP source
    /// and audio from the WAV's AVAssetReader. The writer inputs use
    /// requestMediaDataWhenReady on their own queues, so the picture is fed on
    /// a video queue that pulls frames as the encoder is ready. The frame
    /// provider is created by the caller so the cancellation handler can
    /// reach it — a cancelled job must wake the provider's workers, not leave
    /// them parked on a full buffer forever.
    private func pumpDCPNative(source: DCPExportSource,
                               frameProvider: DCPFrameProvider,
                               audioOutput: AVAssetReaderTrackOutput?,
                               audioReader: AVAssetReader?,
                               sink: NativeAssetWriterSink,
                               captionAuthor: CEA608TrackAuthor?,
                               keepEvery: Int,
                               totalFrames: Int,
                               startWallClock: Date,
                               progress: @escaping (ExportProgress) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let state = PumpState()
            let group = DispatchGroup()
            frameProvider.startPrefetch()

            // Video
            group.enter()
            let videoQueue = DispatchQueue(label: "com.alphasub.export.dcp.video")
            sink.videoInput.requestMediaDataWhenReady(on: videoQueue) {
                while sink.videoInput.isReadyForMoreMediaData {
                    if state.isFailed { sink.videoInput.markAsFinished(); group.leave(); return }
                    guard let next = frameProvider.next() else {
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    if let err = next.error {
                        state.fail(err)
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    guard let buffer = next.buffer else { continue }
                    let pts = CMTime(seconds: Double(next.frameIndex) / max(source.fps, 1),
                                     preferredTimescale: 60000)
                    if !sink.pixelAdaptor.append(buffer, withPresentationTime: pts) {
                        state.fail(sink.error ?? VideoExportError.writerFailed("append failed"))
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    if next.frameIndex % 25 == 0 {
                        let elapsed = max(Date().timeIntervalSince(startWallClock), 0.001)
                        let written = next.frameIndex / max(next.keepEvery, 1)
                        progress(ExportProgress(
                            phase: .encoding,
                            fraction: min(Double(written) / Double(totalFrames), 0.98),
                            fps: Double(written) / elapsed,
                            framesWritten: written,
                            totalFrames: totalFrames))
                    }
                }
            }

            // Closed captions (c608): one pre-scheduled sample per output frame.
            if let captionAuthor, let captionInput = sink.captionInput {
                group.enter()
                let captionQueue = DispatchQueue(label: "com.alphasub.export.dcp.captions")
                var captionFrame = 0
                captionInput.requestMediaDataWhenReady(on: captionQueue) {
                    while captionInput.isReadyForMoreMediaData {
                        if state.isFailed || captionFrame >= captionAuthor.totalFrames {
                            captionInput.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let sample = captionAuthor.sample(forFrame: captionFrame) else {
                            captionFrame += 1
                            continue
                        }
                        if !captionInput.append(sample) {
                            state.fail(sink.error ?? VideoExportError.writerFailed("caption append failed"))
                            captionInput.markAsFinished()
                            group.leave()
                            return
                        }
                        captionFrame += 1
                    }
                }
            }

            // Audio
            if let audioOutput, let audioInput = sink.audioInput {
                group.enter()
                let audioQueue = DispatchQueue(label: "com.alphasub.export.dcp.audio")
                audioInput.requestMediaDataWhenReady(on: audioQueue) {
                    while audioInput.isReadyForMoreMediaData {
                        if state.isFailed { audioInput.markAsFinished(); group.leave(); return }
                        guard let sample = audioOutput.copyNextSampleBuffer() else {
                            // The end of the sound, or a read that failed: the
                            // second left a file whose sound stops early.
                            if let audioReader, audioReader.status == .failed {
                                state.fail(VideoExportError.soundUnreadable(audioReader.error?.localizedDescription))
                            }
                            audioInput.markAsFinished()
                            group.leave()
                            return
                        }
                        if !audioInput.append(sample) {
                            state.fail(sink.error ?? VideoExportError.writerFailed("audio append failed"))
                            audioInput.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue(label: "com.alphasub.export.dcp.done")) {
                if let error = state.error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    // MARK: - Mux passes

    /// Writes each soft-sub track to a temp SRT/ASS file for muxing.
    private func subtitleInputs(for job: VideoExportJob) throws -> [FFmpegMuxer.SubtitleInput] {
        var kind = SubtitleMode.SoftSubKind.srt
        if case .soft(let k) = job.preset.subtitleDefault { kind = k }
        if kind != .ass { kind = .srt }
        let tempDir = FileManager.default.temporaryDirectory
        var inputs: [FFmpegMuxer.SubtitleInput] = []
        for (idx, track) in job.softSubTracks.enumerated() {
            guard !track.subtitles.isEmpty else { continue }
            let data: Data
            let ext: String
            switch kind {
            case .ass:
                data = try ASSExporter.export([track], options: nil)
                ext = "ass"
            default:
                data = try SRTExporter.export([track], options: nil)
                ext = "srt"
            }
            let url = tempDir.appendingPathComponent("alphasub-mux-\(job.id.uuidString)-\(idx).\(ext)")
            try data.write(to: url)
            inputs.append(FFmpegMuxer.SubtitleInput(
                fileURL: url,
                codec: ext,
                language: track.language.rawValue,
                title: track.name,
                isDefault: idx == 0))
        }
        return inputs
    }

    private func muxIntoMKV(job: VideoExportJob, videoURL: URL) throws {
        let subs = try subtitleInputs(for: job)
        defer { for s in subs { try? FileManager.default.removeItem(at: s.fileURL) } }
        try FFmpegMuxer.muxMKV(videoURL: videoURL, subtitles: subs, to: job.outputURL)
    }

    private func addMovTextTrack(_ track: Track, to videoURL: URL) throws {
        guard !track.subtitles.isEmpty else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-movtext-\(UUID().uuidString).srt")
        try SRTExporter.export([track], options: nil).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try FFmpegMuxer.addMovText(to: videoURL, subtitle: FFmpegMuxer.SubtitleInput(
            fileURL: url, codec: "srt",
            language: track.language.rawValue,
            title: track.name, isDefault: true))
    }

    // MARK: - ffmpeg pipe pump (sequential; blocking writes give backpressure)

    private func pumpToPipe(reader: AVAssetReader,
                            videoOutput: AVAssetReaderTrackOutput,
                            sink: FFmpegPipeSink,
                            composer: OverlayComposer,
                            overlayProvider: SubtitleOverlayProvider?,
                            bitcRenderer: TimecodeBurnRenderer?,
                            watermarkOverlay: PlacedOverlay?,
                            keepEvery: Int,
                            totalFrames: Int,
                            startWallClock: Date,
                            progress: @escaping (ExportProgress) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                var frameIndex = 0
                var written = 0
                do {
                    while let sample = videoOutput.copyNextSampleBuffer() {
                        defer { frameIndex += 1 }
                        if frameIndex % keepEvery != 0 { continue }
                        guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                        let pts = CMSampleBufferGetPresentationTimeStamp(sample)

                        let overlay = overlayProvider?.overlay(at: pts.seconds)
                        var placed: [PlacedOverlay] = []
                        if let bitc = bitcRenderer?.overlay(forSourceFrame: frameIndex) {
                            placed.append(bitc)
                        }
                        if let watermarkOverlay { placed.append(watermarkOverlay) }

                        let outBuffer: CVPixelBuffer
                        if composer.canPassThrough(fullFrame: overlay, placed: placed) {
                            outBuffer = pixels
                        } else if let composed = composer.compose(source: pixels, fullFrame: overlay,
                                                                  placed: placed) {
                            outBuffer = composed
                        } else {
                            throw VideoExportError.writerFailed("frame composition failed")
                        }
                        try sink.append(outBuffer)
                        written += 1
                        if written % 25 == 0 {
                            let elapsed = max(Date().timeIntervalSince(startWallClock), 0.001)
                            progress(ExportProgress(
                                phase: .encoding,
                                fraction: min(Double(written) / Double(totalFrames), 0.94),
                                fps: Double(written) / elapsed,
                                framesWritten: written,
                                totalFrames: totalFrames))
                        }
                    }
                    if reader.status == .failed {
                        throw VideoExportError.sourceUnreadable(
                            reader.error?.localizedDescription ?? "decode failed")
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Native frame/audio/caption pump

    /// Drives the writer inputs with requestMediaDataWhenReady on their own
    /// serial queues, bridging completion back into async.
    private func pump(reader: AVAssetReader,
                      videoOutput: AVAssetReaderTrackOutput,
                      audioOutput: AVAssetReaderTrackOutput?,
                      sink: NativeAssetWriterSink,
                      composer: OverlayComposer,
                      overlayProvider: SubtitleOverlayProvider?,
                      bitcRenderer: TimecodeBurnRenderer?,
                      watermarkOverlay: PlacedOverlay?,
                      captionAuthor: CEA608TrackAuthor?,
                      keepEvery: Int,
                      totalFrames: Int,
                      startWallClock: Date,
                      progress: @escaping (ExportProgress) -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let state = PumpState()
            let group = DispatchGroup()

            // Video
            group.enter()
            let videoQueue = DispatchQueue(label: "com.alphasub.export.video")
            var frameIndex = 0
            var written = 0
            sink.videoInput.requestMediaDataWhenReady(on: videoQueue) {
                while sink.videoInput.isReadyForMoreMediaData {
                    if state.isFailed { sink.videoInput.markAsFinished(); group.leave(); return }
                    guard let sample = videoOutput.copyNextSampleBuffer() else {
                        if reader.status == .failed {
                            state.fail(VideoExportError.sourceUnreadable(
                                reader.error?.localizedDescription ?? "decode failed"))
                        }
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    defer { frameIndex += 1 }
                    if frameIndex % keepEvery != 0 { continue }
                    guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)

                    let overlay = overlayProvider?.overlay(at: pts.seconds)
                    var placed: [PlacedOverlay] = []
                    if let bitc = bitcRenderer?.overlay(forSourceFrame: frameIndex) {
                        placed.append(bitc)
                    }
                    if let watermarkOverlay { placed.append(watermarkOverlay) }
                    let outBuffer: CVPixelBuffer
                    if composer.canPassThrough(fullFrame: overlay, placed: placed) {
                        outBuffer = pixels
                    } else if let composed = composer.compose(source: pixels, fullFrame: overlay,
                                                              placed: placed) {
                        outBuffer = composed
                    } else {
                        state.fail(VideoExportError.writerFailed("frame composition failed"))
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    if !sink.pixelAdaptor.append(outBuffer, withPresentationTime: pts) {
                        state.fail(sink.error ?? VideoExportError.writerFailed("append failed"))
                        sink.videoInput.markAsFinished()
                        group.leave()
                        return
                    }
                    written += 1
                    if written % 25 == 0 {
                        let elapsed = max(Date().timeIntervalSince(startWallClock), 0.001)
                        progress(ExportProgress(
                            phase: .encoding,
                            fraction: min(Double(written) / Double(totalFrames), 0.98),
                            fps: Double(written) / elapsed,
                            framesWritten: written,
                            totalFrames: totalFrames))
                    }
                }
            }

            // Closed captions (c608): one pre-scheduled sample per output frame.
            if let captionAuthor, let captionInput = sink.captionInput {
                group.enter()
                let captionQueue = DispatchQueue(label: "com.alphasub.export.captions")
                var captionFrame = 0
                captionInput.requestMediaDataWhenReady(on: captionQueue) {
                    while captionInput.isReadyForMoreMediaData {
                        if state.isFailed || captionFrame >= captionAuthor.totalFrames {
                            captionInput.markAsFinished()
                            group.leave()
                            return
                        }
                        guard let sample = captionAuthor.sample(forFrame: captionFrame) else {
                            captionFrame += 1
                            continue
                        }
                        if !captionInput.append(sample) {
                            state.fail(sink.error ?? VideoExportError.writerFailed("caption append failed"))
                            captionInput.markAsFinished()
                            group.leave()
                            return
                        }
                        captionFrame += 1
                    }
                }
            }

            // Audio
            if let audioOutput, let audioInput = sink.audioInput {
                group.enter()
                let audioQueue = DispatchQueue(label: "com.alphasub.export.audio")
                audioInput.requestMediaDataWhenReady(on: audioQueue) {
                    while audioInput.isReadyForMoreMediaData {
                        if state.isFailed { audioInput.markAsFinished(); group.leave(); return }
                        guard let sample = audioOutput.copyNextSampleBuffer() else {
                            audioInput.markAsFinished()
                            group.leave()
                            return
                        }
                        if !audioInput.append(sample) {
                            state.fail(sink.error ?? VideoExportError.writerFailed("audio append failed"))
                            audioInput.markAsFinished()
                            group.leave()
                            return
                        }
                    }
                }
            }

            group.notify(queue: DispatchQueue(label: "com.alphasub.export.done")) {
                if let error = state.error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume()
                }
            }
        }
    }

    private func load(_ track: AVAssetTrack) async throws -> (CGSize, CGAffineTransform, Double) {
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let fps = try await track.load(.nominalFrameRate)
        return (naturalSize, transform, Double(fps))
    }

    /// The source's color signaling (primaries/transfer/matrix), read from
    /// the track's format description so the writer can tag the output
    /// truthfully. nil when the source is untagged.
    private func colorProperties(of track: AVAssetTrack) async throws -> [String: String]? {
        let descs = try await track.load(.formatDescriptions)
        guard let desc = descs.first else { return nil }
        func ext(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(desc, extensionKey: key) as? String
        }
        guard let primaries = ext(kCMFormatDescriptionExtension_ColorPrimaries),
              let transfer = ext(kCMFormatDescriptionExtension_TransferFunction),
              let matrix = ext(kCMFormatDescriptionExtension_YCbCrMatrix) else { return nil }
        return ["primaries": primaries, "transfer": transfer, "matrix": matrix]
    }
}

/// Failure flag shared by the pump queues. First error wins.
private final class PumpState: @unchecked Sendable {
    // Lock-guarded: the pump queues and the completion read/write this.
    private let lock = NSLock()
    private var _error: Error?

    var isFailed: Bool { lock.lock(); defer { lock.unlock() }; return _error != nil }
    var error: Error? { lock.lock(); defer { lock.unlock() }; return _error }
    func fail(_ e: Error) {
        lock.lock(); defer { lock.unlock() }
        if _error == nil { _error = e }
    }
}

// MARK: - DCP frame prefetch buffer

/// Bridges the async `DCPExportSource.frame(at:)` API with the synchronous
/// `AVAssetWriterInput.requestMediaDataWhenReady` callback. Worker THREADS
/// decode frames into a bounded ring ahead of demand; the video queue pulls
/// composed frames out synchronously. Backpressure is natural: if the buffer
/// is full, the worker parks; if empty, the video queue returns and
/// `requestMediaDataWhenReady` fires again when the sink is ready.
///
/// Workers are dedicated `Thread`s, not `Task`s, on purpose: parking on the
/// condition variable BLOCKS the thread, and on the Swift-concurrency
/// cooperative pool enough blocked workers + in-flight Grok decodes starve
/// the pool entirely — AVFoundation's CoreMedia machinery then can't get
/// scheduled and the export wedges with zero CPU (2026-08-17). A parked
/// dedicated thread costs nothing the pool notices.
///
/// Thread safety: workers run on their own threads while the video queue
/// pulls on a serial DispatchQueue. A condition guards the shared buffer,
/// indices and error state. The DCP source itself is a Sendable actor so its
/// internal state is already isolated.
private final class DCPFrameProvider: @unchecked Sendable {
    struct NextResult {
        let frameIndex: Int
        let buffer: CVPixelBuffer?
        let error: Error?
        let keepEvery: Int
    }

    private let source: DCPExportSource
    private let keepEvery: Int
    private let totalFrames: Int
    private let overlayProvider: SubtitleOverlayProvider?
    private let bitcRenderer: TimecodeBurnRenderer?
    private let watermarkOverlay: PlacedOverlay?
    private let composer: OverlayComposer
    private let fps: Double

    private let lock = NSLock()
    private let bufferCond = NSCondition()
    /// Decoded frames keyed by index — workers complete out of order, so a
    /// dict avoids the O(n log n) sort-per-insert a sorted array would need.
    /// The consumer pulls keys in ascending order.
    private var decoded: [Int: CVPixelBuffer] = [:]
    private var nextDecodeIndex = 0
    private var nextConsumeIndex = 0   // next global frame to consume (pre-keepEvery)
    private var decodedCount = 0       // total frames that finished decoding
    private var decodeError: Error?
    private var finishedDecoding = false
    private let bufferSize = 16

    init(source: DCPExportSource, keepEvery: Int, totalFrames: Int,
         overlayProvider: SubtitleOverlayProvider?,
         bitcRenderer: TimecodeBurnRenderer?,
         watermarkOverlay: PlacedOverlay?,
         composer: OverlayComposer, fps: Double) {
        self.source = source
        self.keepEvery = max(1, keepEvery)
        self.totalFrames = totalFrames
        self.overlayProvider = overlayProvider
        self.bitcRenderer = bitcRenderer
        self.watermarkOverlay = watermarkOverlay
        self.composer = composer
        self.fps = fps
    }

    /// Starts the background decode loop. Call once before pulling frames.
    /// Runs `parallelism` worker THREADS so the DCP source's internal
    /// parallelism (Grok subprocesses + Metal XYZ converter) is fully
    /// exercised — a serial loop would bottleneck on one frame at a time and
    /// never let the source's decode-ahead ring engage.
    func startPrefetch() {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let parallelism = max(4, cores)
        for _ in 0..<parallelism {
            let worker = Thread { [weak self] in self?.decodeWorker() }
            worker.qualityOfService = .userInitiated
            worker.start()
        }
    }

    /// Wakes every parked worker and consumer and makes them exit. A
    /// cancelled job must not leave a dozen threads parked on the condition
    /// (they pin the provider, the source and its MXF file handles for the
    /// rest of the process).
    func cancel() {
        bufferCond.lock()
        if decodeError == nil { decodeError = CancellationError() }
        finishedDecoding = true
        bufferCond.broadcast()
        bufferCond.unlock()
    }

    /// One decode worker. Loops claiming the next frame index, decoding it,
    /// composing it, and pushing it into the bounded buffer. Exits when all
    /// frames are decoded, an error occurs, or the job is cancelled.
    ///
    /// The per-frame body runs inside an autorelease pool: this is a bare
    /// `Thread`, which has none of its own, and the compose path (CIImage /
    /// CIContext.render / Metal textures) autoreleases megabytes per frame.
    /// Without the pool those objects accumulate until the thread exits —
    /// measured at tens of GB over a feature-length export (2026-08-17).
    private func decodeWorker() {
        while true {
            // Claim the next frame index (backpressure: wait if the buffer
            // is full so we don't decode hundreds of frames ahead of demand).
            bufferCond.lock()
            while decoded.count >= bufferSize, decodeError == nil, !finishedDecoding {
                bufferCond.wait()
            }
            if decodeError != nil { bufferCond.unlock(); return }
            if nextDecodeIndex >= totalFrames { bufferCond.unlock(); return }
            let idx = nextDecodeIndex
            nextDecodeIndex += 1
            bufferCond.unlock()

            do {
                try autoreleasepool {
                    let pixels = try fetchFrame(at: idx)
                    let overlay = overlayProvider?.overlay(at: Double(idx) / max(fps, 1))
                    var placed: [PlacedOverlay] = []
                    if let bitc = bitcRenderer?.overlay(forSourceFrame: idx) {
                        placed.append(bitc)
                    }
                    if let watermarkOverlay { placed.append(watermarkOverlay) }

                    let outBuffer: CVPixelBuffer
                    if composer.canPassThrough(fullFrame: overlay, placed: placed) {
                        outBuffer = pixels
                    } else if let composed = composer.compose(source: pixels, fullFrame: overlay,
                                                              placed: placed) {
                        outBuffer = composed
                    } else {
                        throw VideoExportError.writerFailed("frame composition failed")
                    }
                    bufferCond.lock()
                    decoded[idx] = outBuffer
                    decodedCount += 1
                    if decodedCount >= totalFrames, !finishedDecoding {
                        finishedDecoding = true
                        bufferCond.broadcast()
                    } else {
                        bufferCond.signal()
                    }
                    bufferCond.unlock()
                }
            } catch {
                bufferCond.lock()
                if decodeError == nil {
                    decodeError = error
                    finishedDecoding = true
                    bufferCond.broadcast()
                }
                bufferCond.unlock()
                return
            }
        }
    }

    /// Awaits one decoded frame from the async source without touching the
    /// cooperative pool's threads: the fetch Task only ever SUSPENDS (the
    /// blocking subprocess wait lives behind the source's decode gate), and
    /// the only thread parked on the semaphore is this worker's own.
    private func fetchFrame(at index: Int) throws -> CVPixelBuffer {
        final class Box: @unchecked Sendable { var result: Result<CVPixelBuffer, Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task {
            defer { done.signal() }
            do { box.result = .success(try await source.frame(at: index)) }
            catch { box.result = .failure(error) }
        }
        done.wait()
        return try box.result!.get()
    }

    /// Returns the next composed frame to encode (skipping frames per
    /// keepEvery). nil when all frames have been consumed. The error is set
    /// when the decode loop failed. Blocks until a frame is available or the
    /// loop finishes — but only the video queue calls this, and only when the
    /// sink is ready, so it never blocks the main thread.
    func next() -> NextResult? {
        while true {
            bufferCond.lock()
            // Wait until the next-in-order frame is available, decoding is
            // finished, or an error occurred.
            while decoded[nextConsumeIndex] == nil, !finishedDecoding, decodeError == nil {
                bufferCond.wait()
            }
            if let err = decodeError {
                bufferCond.unlock()
                return NextResult(frameIndex: nextConsumeIndex, buffer: nil,
                                   error: err, keepEvery: keepEvery)
            }
            // Pull frames in ascending order, skipping per keepEvery.
            if let buffer = decoded[nextConsumeIndex] {
                let idx = nextConsumeIndex
                decoded.removeValue(forKey: idx)
                nextConsumeIndex += 1
                bufferCond.signal()   // wake a blocked worker
                bufferCond.unlock()
                if idx % keepEvery == 0 {
                    return NextResult(frameIndex: idx, buffer: buffer, error: nil,
                                      keepEvery: keepEvery)
                }
                // Skip this frame (decimation) — loop for the next one.
                continue
            }
            // No frame at nextConsumeIndex and decoding is finished → done.
            if finishedDecoding {
                bufferCond.unlock()
                return nil
            }
            bufferCond.unlock()
        }
    }
}
