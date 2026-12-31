import Foundation
import CryptoKit
import AlphaSubCore

// MARK: - DCP media extraction (audio + viewing proxy)
//
// An imported OV carries JPEG2000 picture and PCM audio in MXF — neither
// playable by AVFoundation. For subtitling we offer two ffmpeg-powered
// bridges, cached per composition:
//
//  • Audio WAV (fast, ~seconds): every reel's 429-3 PCM decoded to one
//    stereo 48 kHz WAV — enough to spot against the waveform.
//  • Viewing proxy (slow, JPEG2000 decode): 720p H.264 MP4 with audio —
//    full playback in the player. Progress reported, cancellable.

public final class DCPMediaExtractor {

    public enum ExtractError: LocalizedError {
        case ffmpegMissing
        case noAsset(String)
        case cancelled
        case failed(String)
        /// The composition has no sound track: not a failure to read one.
        case noSoundTrack
        /// A sound track referenced but not in this package — as a Version
        /// File's is, in its Original Version; a damaged asset map reads the
        /// same, so no more than that is claimed. Not a failure to read one.
        case soundNotInThisPackage

        /// True for the two outcomes that mean "this composition has no sound
        /// of its own here" rather than "its sound could not be read": a host
        /// plays such a composition in silence (`SilentTransport`) instead of
        /// reporting a fault.
        public var isNoSoundOfItsOwn: Bool {
            switch self {
            case .noSoundTrack, .soundNotInThisPackage: return true
            default: return false
            }
        }

        public var errorDescription: String? {
            switch self {
            case .ffmpegMissing:
                return String(localized: "ffmpeg is required to read DCP media but wasn't found. Install the latest AlphaSUB release or install ffmpeg with Homebrew.")
            case .noAsset(let kind):
                return String(localized: "This DCP has no \(kind) asset on disk.")
            case .cancelled:
                return String(localized: "Extraction cancelled.")
            case .failed(let m):
                return String(localized: "DCP media extraction failed. \(m)")
            // Worded exactly as before they had cases of their own.
            case .noSoundTrack:
                let m = String(localized: "This composition has no sound track.")
                return String(localized: "DCP media extraction failed. \(m)")
            case .soundNotInThisPackage:
                let m = String(localized: "The sound track is not in this package — it is a Version File (VF), so its picture and sound come from the Original Version. Open the OV, or place it beside this package.")
                return String(localized: "DCP media extraction failed. \(m)")
            }
        }
    }

    /// The running tool and the cancel flag, under one lock: `cancel()`
    /// comes from another thread.
    let running = RunningProcess()
    private var cancelled: Bool { running.wasCancelled }
    /// Test hook: run against a specific ffmpeg binary (e.g. the bundled
    /// minimal build) instead of FFTool's resolution order.
    public var ffmpegOverride: String?
    /// Resolved AES-128 content keys for an encrypted package, keyed by the
    /// CPL KeyId (from `DCPPackageReader.ImportResult.contentKeys`). Sound
    /// MXFs whose asset carries a matching KeyId are decrypted with the
    /// bundled asdcp-unwrap before ffmpeg sees them.
    public var contentKeys: [UUID: Data] = [:]
    /// Test hook: explicit asdcp-unwrap path.
    public var asdcpUnwrapOverride: String?

    public init() {}

    private var resolvedFFmpeg: String? { ffmpegOverride ?? FFTool.ffmpeg }

    private var resolvedAsdcpUnwrap: String? {
        if let asdcpUnwrapOverride { return asdcpUnwrapOverride }
        if let dir = DCPValidator.bundledAsdcpDirectory() {
            return dir + "/asdcp-unwrap"
        }
        for candidate in ["/opt/homebrew/bin/asdcp-unwrap", "/usr/local/bin/asdcp-unwrap"]
        where ExecutableArchitecture.canExecute(atPath: candidate) {
            return candidate
        }
        return nil
    }

    // MARK: Cache

    /// Owner-only (0700): it holds sound decrypted from encrypted packages.
    /// Created that way, and an existing one repaired once per run.
    public static func cacheDirectory(for composition: DCPComposition) -> URL {
        let root = cacheRoot
        try? PrivateFiles.ensureDirectory(root)
        PrivateFiles.repairOnce(root)
        return root.appendingPathComponent(composition.uuid.uuidString.lowercased(), isDirectory: true)
    }

    /// `~/Library/Application Support/AlphaSub/DCPMedia`, one folder per
    /// composition. Both apps write it.
    ///
    /// Under a test runner, a folder of the run's own: a test that extracts
    /// a composition's sound wrote it where the apps keep theirs — nine
    /// folders from one run of AlphaDCP's suite on 2026-12-30 — and the
    /// sweep that follows an extraction then held the operator's real cache
    /// to a ceiling on a test's behalf.
    public static var cacheRoot: URL {
        testRunCacheRoot
            ?? AppPaths.applicationSupportDirectory.appendingPathComponent("DCPMedia", isDirectory: true)
    }

    /// `<temp>/AlphaSub-test-DCPMedia-<pid>` when XCTest is loaded in this
    /// process, which it never is in an app. Gone with the run that made it.
    static let testRunCacheRoot: URL? = {
        guard NSClassFromString("XCTestCase") != nil else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaSub-test-DCPMedia-\(ProcessInfo.processInfo.processIdentifier)",
                                    isDirectory: true)
        atexit_b { try? FileManager.default.removeItem(at: folder) }
        return folder
    }()

    /// Keep the cache from growing for ever (see `DiskCacheJanitor`): the
    /// scratch a crash or a force quit left in a composition's folder, then
    /// folders unused for `policy.maxAge`, then the least recently used until
    /// the whole is under `policy.maxBytes`. Everything here is extracted
    /// again on the next play: a DCP project in either app finds its sound by
    /// composition, never by a path saved into the project.
    ///
    /// Call at launch, and after an extraction (with `keeping` that
    /// composition), from a background queue: it walks the folder.
    @discardableResult
    public static func sweepCache(policy: DiskCacheJanitor.Policy = .mediaDefault,
                                  keeping composition: DCPComposition? = nil,
                                  now: Date = Date(),
                                  root: URL? = nil) -> DiskCacheJanitor.Result {
        let root = root ?? cacheRoot
        let kept = composition.map { $0.uuid.uuidString.lowercased() }
        var result = DiskCacheJanitor.Result()
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil)) ?? []
        // Decrypted plaintext whose writer is gone goes at once, in every
        // folder — the composition just played's too: no later pass writes
        // its name again, and it is the sound of an encrypted package in
        // the clear. Its name says which process wrote it.
        for folder in folders {
            let orphans = DiskCacheJanitor.removeLeftovers(in: folder, olderThan: -.infinity, now: now) { name in
                guard name.hasPrefix("decrypt-") else { return false }
                return Self.decryptWriterIsGone(name, in: folder)
            }
            result.removedEntries += orphans.removedEntries
            result.freedBytes += orphans.freedBytes
        }
        for folder in folders where folder.lastPathComponent != kept {
            // Raw PCM and decrypted sound are removed by the pass that made
            // them, unless it never got to: a crash leaves a feature-sized
            // file, and in the decrypted case plaintext essence. A day keeps
            // a pass running in the other app out of reach.
            //
            // And the 24-bit sound an export made for itself: the export
            // removes it when it ends, unless the app was quit under it —
            // eight gigabytes for a feature's 5.1, which nothing reads again.
            let leftovers = DiskCacheJanitor.removeLeftovers(in: folder, olderThan: 86_400, now: now) { name in
                (name.hasPrefix("audio") && name.hasSuffix(".raw"))
                    || name.hasPrefix("decrypt-") || name.hasPrefix("proxy-partial")
                    || Self.isExportSound(name)
            }
            result.removedEntries += leftovers.removedEntries
            result.freedBytes += leftovers.freedBytes
        }
        // A folder an interrupted first extraction left empty.
        let empties = DiskCacheJanitor.removeLeftovers(in: root, olderThan: 86_400, now: now) { name in
            guard name != kept else { return false }
            let entries = (try? FileManager.default.contentsOfDirectory(
                atPath: root.appendingPathComponent(name).path)) ?? ["?"]
            return entries.isEmpty
        }
        result.removedEntries += empties.removedEntries
        let swept = DiskCacheJanitor.sweep(root, policy: policy, now: now) { $0.lastPathComponent == kept }
        result.removedEntries += swept.removedEntries
        result.freedBytes += swept.freedBytes + empties.freedBytes
        return result
    }

    /// File name of the monitoring WAV for `monitor` and this composition's
    /// current sound assets.
    ///
    /// Two things are keyed in, and both had to be. The monitor, because two
    /// monitors produce two different WAVs and a cache keyed only on the
    /// composition would hand back the previous mode's file and make the
    /// setting look broken. And a digest of the reels' sound windows, because
    /// the composition UUID does not change when an operator assigns a
    /// different asset to a reel — the stale WAV was handed straight back, so
    /// the picture was the new one and the sound was the old one, and saving
    /// and re-opening the project did not help since the cache outlives it.
    ///
    /// And the sample size, when it is not the 16 bits a room is played from:
    /// a file made to be kept asks for the DCP's own 24, and must never be
    /// handed the 16-bit one the player made of the same mix.
    static func audioCacheFilename(for composition: DCPComposition,
                                   monitor: DCPAudioMonitor,
                                   bitsPerSample: Int = 16) -> String {
        let base = (monitor.cacheFilename as NSString).deletingPathExtension
        let depth = bitsPerSample == 24 ? "24bit-" : ""
        return "\(base)-\(depth)\(assetDigest(for: composition)).wav"
    }

    /// Where the WAV for `monitor` at this sample size is cached, whether or
    /// not it has been extracted yet.
    public static func audioCacheURL(for composition: DCPComposition,
                                     monitor: DCPAudioMonitor = .default,
                                     bitsPerSample: Int = 16) -> URL {
        cacheDirectory(for: composition)
            .appendingPathComponent(audioCacheFilename(for: composition, monitor: monitor,
                                                       bitsPerSample: bitsPerSample))
    }

    /// Short, stable digest of everything about this composition that changes
    /// what the monitoring WAV should contain.
    static func assetDigest(for composition: DCPComposition) -> String {
        var text = String(format: "%.6f", composition.editRate)
        for reel in composition.reels {
            text += "|\(reel.durationEditUnits)"
            if let sound = reel.sound {
                text += ";\(sound.filePath ?? "-")"
                text += ";\(sound.entryPoint);\(sound.duration)"
                text += ";\(sound.keyID?.uuidString ?? "-")"
            } else {
                text += ";none"
            }
        }
        let hash = SHA256.hash(data: Data(text.utf8))
        return hash.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// The cached WAV for `monitor` and the composition's current assets, if
    /// one has already been extracted.
    public static func cachedAudioURL(for composition: DCPComposition,
                                      monitor: DCPAudioMonitor = .default,
                                      bitsPerSample: Int = 16) -> URL? {
        let url = audioCacheURL(for: composition, monitor: monitor, bitsPerSample: bitsPerSample)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        DiskCacheJanitor.markUsed(url)
        return url
    }

    /// Delete monitoring WAVs for this composition that no longer describe its
    /// assets. Without this every asset swap leaves a feature-length WAV behind
    /// in Application Support forever.
    ///
    /// An export's own 24-bit sound made or read within the day is left
    /// alone: it belongs to a job, queued with the composition as it was
    /// then, that will read it and remove it. Older than that, its job is
    /// gone and it goes like the others.
    static func pruneStaleAudioCaches(for composition: DCPComposition, now: Date = Date()) {
        let dir = cacheDirectory(for: composition)
        // Kept by digest rather than by an exhaustive list of monitor names:
        // the monitor is a struct with a continuous gain, so there is no finite
        // set of valid filenames — but every WAV that still describes these
        // assets carries this digest, whichever monitor produced it.
        let current = "-\(assetDigest(for: composition)).wav"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("audio") && name.hasSuffix(".wav")
            && !name.hasSuffix(current) {
            let url = dir.appendingPathComponent(name)
            if isExportSound(name),
               let used = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               now.timeIntervalSince(used) <= 86_400 { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// True for the name of a sound file made for exports alone: the 24-bit
    /// stereo mix or the 24-bit discrete channels. The player's are 16-bit.
    static func isExportSound(_ name: String) -> Bool {
        name.hasPrefix("audio") && name.hasSuffix(".wav") && name.contains("-24bit-")
    }

    public static func cachedProxyURL(for composition: DCPComposition) -> URL? {
        let url = cacheDirectory(for: composition).appendingPathComponent("proxy.mp4")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A COMPLETED progressive proxy (playlist closed with ENDLIST).
    public static func cachedProgressiveProxyURL(for composition: DCPComposition) -> URL? {
        let url = cacheDirectory(for: composition)
            .appendingPathComponent("hls", isDirectory: true)
            .appendingPathComponent("proxy.m3u8")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              text.contains("#EXT-X-ENDLIST") else { return nil }
        return url
    }

    /// Progressive viewing proxy: JPEG2000 decoded into a growing HLS
    /// stream (fMP4 segments). `onPlayable` fires once enough is encoded to
    /// start playback (~seconds) — AVPlayer follows the event playlist as it
    /// grows, so the picture is on screen while encoding continues faster
    /// than realtime in the background.
    public func generateProgressiveProxy(composition: DCPComposition,
                                         limitSeconds: Double? = nil,
                                         onPlayable: @escaping (URL) -> Void,
                                         progress: @escaping (Double) -> Void) throws -> URL {
        guard let ffmpeg = resolvedFFmpeg else { throw ExtractError.ffmpegMissing }
        guard composition.reels.count == 1 else {
            throw ExtractError.failed(String(localized: "Multi-reel proxy generation is not supported yet — use Load DCP Audio for spotting."))
        }
        guard let picturePath = composition.reels[0].picture?.filePath else {
            throw ExtractError.noAsset("picture")
        }
        if composition.reels[0].picture?.keyID != nil {
            throw ExtractError.failed(String(localized: "The picture is encrypted — a viewing proxy can't be built (ffmpeg can't decrypt DCP essence). Real-time playback on Apple Silicon plays it directly."))
        }
        let (soundPath, tempSound) = try plaintextSoundPath(composition: composition)
        defer { if let tempSound { try? FileManager.default.removeItem(at: tempSound) } }

        let hlsDir = Self.cacheDirectory(for: composition)
            .appendingPathComponent("hls", isDirectory: true)
        try? FileManager.default.removeItem(at: hlsDir)
        try FileManager.default.createDirectory(at: hlsDir, withIntermediateDirectories: true)
        let playlistURL = hlsDir.appendingPathComponent("proxy.m3u8")

        var args = ["-y", "-hide_banner", "-nostdin",
                    "-i", picturePath]
        if let soundPath { args += ["-i", soundPath] }
        args += ["-map", "0:v:0"]
        if let soundPath {
            // Same layout trap as `extractAudio`: `-ac 2` cannot fold a
            // 16-channel Bv2.1 bed, and the whole proxy fails with it.
            args += ["-map", "1:a:0"]
            args += DCPAudioMonitor.foldDownMatrix(channels: Self.channelCount(of: soundPath) ?? 0)
                .map { ["-af", $0] } ?? ["-ac", "2"]
            args += ["-c:a", "aac", "-b:a", "192k"]
        }
        args += ["-vf", "scale=-2:720",
                 "-c:v", "h264_videotoolbox", "-b:v", "6M",
                 "-f", "hls",
                 "-hls_time", "4",
                 "-hls_playlist_type", "event",
                 "-hls_segment_type", "fmp4",
                 "-hls_fmp4_init_filename", "init.mp4",
                 "-hls_segment_filename", hlsDir.appendingPathComponent("seg_%04d.m4s").path,
                 "-progress", "pipe:1", "-v", "error"]
        if let limitSeconds { args += ["-t", String(limitSeconds)] }
        args += [playlistURL.path]

        var totalSeconds = Double(composition.reels[0].durationEditUnits) / composition.editRate
        if let limitSeconds { totalSeconds = min(totalSeconds, limitSeconds) }
        var buffer = Data()
        var playableFired = false
        try runStreaming(ffmpeg: ffmpeg, args: args) { chunk in
            buffer.append(chunk)
            while let range = buffer.range(of: Data("\n".utf8)) {
                let line = String(data: buffer.subdata(in: buffer.startIndex..<range.lowerBound),
                                  encoding: .utf8) ?? ""
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst("out_time_us=".count)) {
                    if totalSeconds > 0 {
                        progress(min(us / 1_000_000 / totalSeconds, 0.999))
                    }
                    // Two segments (~8 s) buffered → hand the playlist to the
                    // player.
                    if !playableFired, us >= 9_000_000,
                       FileManager.default.fileExists(atPath: playlistURL.path) {
                        playableFired = true
                        onPlayable(playlistURL)
                    }
                }
            }
        }
        progress(1)
        return playlistURL
    }

    // MARK: Audio

    /// Decodes every reel's sound MXF to one stereo 16-bit 48 kHz WAV,
    /// through `monitor` — the operator's choice of downmix or soloed
    /// channel. The result is cached under a name that includes that choice.
    /// Multi-reel packages are concatenated as raw PCM (no concat filter
    /// needed, so the minimal bundled ffmpeg suffices). Encrypted sound MXFs
    /// (SMPTE 429-6) are decrypted to a temporary WAV with the bundled
    /// asdcp-unwrap first — ffmpeg cannot read encrypted essence.
    ///
    /// `bitsPerSample` is 16, what a room is played from, or 24 for a mix
    /// that goes into a file to be kept: the fold-down is then summed from
    /// the DCP's 24-bit samples and written at 24, under a name of its own.
    public func extractAudio(composition: DCPComposition,
                             monitor: DCPAudioMonitor = .default,
                             bitsPerSample: Int = 16) throws -> URL {
        guard let url = try extractAudioCore(composition: composition, monitor: monitor,
                                             bitsPerSample: bitsPerSample) else {
            throw ExtractError.failed("audio extraction produced no file")
        }
        return url
    }

    /// Every discrete channel of the composition's sound, as one WAV.
    ///
    /// NOT the monitoring WAV. Every `DCPAudioMonitor` mode yields exactly two
    /// channels — it exists to fold a 5.1 or 16-channel package down to
    /// something a desk can play — so the cached monitoring file cannot show
    /// what the centre or the surrounds are doing. A per-channel waveform or
    /// meter needs the channels kept apart, which is what this writes.
    ///
    /// Cached separately from the monitoring WAV, under its own filename, so
    /// the two never overwrite each other.
    /// `channelLimit` keeps only the first N channels of the package, in
    /// package order. A Bv2.1 sound file is sixteen channels wide and only the
    /// first six or eight are the mix — the rest are HI, VI-N and sync — so
    /// extracting all of them to play a 5.1 costs eleven gigabytes to carry
    /// ten channels nobody will hear.
    ///
    /// `bitsPerSample` is 16, what a room is played from, or 24: a DCP's
    /// sound is 24-bit, and a file made from it to be kept must not lose the
    /// eight low bits on the way.
    public func extractDiscreteAudio(composition: DCPComposition,
                                     channelLimit: Int? = nil,
                                     bitsPerSample: Int = 16) throws -> URL {
        guard let url = try extractAudioCore(composition: composition, monitor: nil,
                                             channelLimit: channelLimit,
                                             bitsPerSample: bitsPerSample) else {
            throw ExtractError.failed("audio extraction produced no file")
        }
        return url
    }

    /// The cached discrete WAV, if one has already been extracted.
    public static func cachedDiscreteAudioURL(for composition: DCPComposition,
                                              channelLimit: Int? = nil,
                                              bitsPerSample: Int = 16) -> URL? {
        let url = discreteAudioCacheURL(for: composition, channelLimit: channelLimit,
                                        bitsPerSample: bitsPerSample)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        DiskCacheJanitor.markUsed(url)
        return url
    }

    /// Where the discrete WAV of this width and sample size is cached,
    /// whether or not it has been extracted yet.
    public static func discreteAudioCacheURL(for composition: DCPComposition,
                                             channelLimit: Int? = nil,
                                             bitsPerSample: Int = 16) -> URL {
        cacheDirectory(for: composition)
            .appendingPathComponent(discreteAudioCacheFilename(for: composition,
                                                               channelLimit: channelLimit,
                                                               bitsPerSample: bitsPerSample))
    }

    /// The width is part of the NAME. Without it a six-channel extraction and
    /// a sixteen-channel one share a file, and the second caller silently gets
    /// the first one's width — the same class of fault as a monitoring cache
    /// that ignores its mode. So is the sample size, for the same reason: a
    /// 24-bit extraction must never be handed a 16-bit file made earlier.
    static func discreteAudioCacheFilename(for composition: DCPComposition,
                                           channelLimit: Int? = nil,
                                           bitsPerSample: Int = 16) -> String {
        let digest = assetDigest(for: composition)
        let depth = bitsPerSample == 24 ? "24bit-" : ""
        guard let channelLimit, channelLimit > 0 else {
            return "audio-discrete-\(depth)\(digest).wav"
        }
        return "audio-discrete-\(channelLimit)ch-\(depth)\(digest).wav"
    }

    /// Channels in the composition's sound files, read from the first reel
    /// whose sound is on disk; nil when there is none or it cannot be read.
    /// Runs ffprobe and waits for it: not for the main thread.
    public static func soundChannelCount(of composition: DCPComposition) -> Int? {
        composition.reels.lazy.compactMap { $0.sound?.filePath }
            .compactMap { channelCount(of: $0) }.first
    }

    /// The ffmpeg `pan` spec that keeps the first `count` channels in order.
    /// Named layouts where one exists, so the WAV carries a channel mask a
    /// player can read rather than an unknown layout — see the 16-channel
    /// Bv2.1 case, where an unknown layout is what breaks `-ac`.
    ///
    /// `sourceChannels` is how wide the file is, when it is narrower than
    /// `count`: the channels it has stay where they are and the others are
    /// silent.
    static func channelSelectFilter(count: Int, sourceChannels: Int? = nil) -> String {
        let layout: String
        switch count {
        case 1: layout = "mono"
        case 2: layout = "stereo"
        case 6: layout = "5.1"
        case 8: layout = "7.1"
        default: layout = "\(count)c"
        }
        let taps = (0..<count).map { channel -> String in
            // `0*c0` and not nothing: an output channel has to be given a
            // source, and a channel the file does not have cannot be named.
            channel < (sourceChannels ?? count) ? "c\(channel)=c\(channel)" : "c\(channel)=0*c0"
        }.joined(separator: "|")
        return "pan=\(layout)|\(taps)"
    }

    /// Every discrete channel of the composition's sound, pushed to `chunk` as
    /// interleaved 16-bit frames, without ever writing a file.
    ///
    /// This exists because the file is the problem. Discrete 16-channel PCM is
    /// 1.5 MB per second, so a two-hour feature is an ELEVEN GIGABYTE cache
    /// file — and six channels is still four. A waveform or a loudness figure
    /// needs the samples, not a copy of them kept on disk.
    ///
    /// `onFormat` is called once, before any audio, with the channel count and
    /// sample rate the chunks will arrive at. `chunk` gets whole frames only,
    /// in timeline order and one call at a time, but not on the calling
    /// thread: decoded sound comes from the thread draining ffmpeg's stdout
    /// (silence for a reel without sound from the calling thread, between
    /// two decodes). All calls have returned when this returns. The buffer is
    /// valid for the call.
    public func streamDiscreteAudio(
        composition: DCPComposition,
        onFormat: @escaping (_ channels: Int, _ sampleRate: Double, _ duration: Double) -> Void,
        chunk: @escaping (UnsafeBufferPointer<Int16>, _ frames: Int, _ channels: Int) -> Void
    ) throws {
        var carry = Data()            // bytes left over from a chunk that split a frame
        var frameBytes = 0
        _ = try extractAudioCore(composition: composition, monitor: nil, onFormat: { channels, rate, duration in
            frameBytes = channels * 2
            onFormat(channels, rate, duration)
        }, sink: { data in
            guard frameBytes > 0 else { return }
            // A pipe splits wherever it likes, including mid-frame. Emitting a
            // partial frame would rotate every channel by one for the rest of
            // the stream — the sound would still be there, in the wrong lanes.
            var buffer = carry
            buffer.append(data)
            let whole = (buffer.count / frameBytes) * frameBytes
            guard whole > 0 else { carry = buffer; return }
            carry = buffer.subdata(in: whole..<buffer.count)
            buffer.removeSubrange(whole..<buffer.count)
            let channels = frameBytes / 2
            buffer.withUnsafeBytes { raw in
                let ints = raw.bindMemory(to: Int16.self)
                chunk(ints, whole / frameBytes, channels)
            }
        })
    }

    /// - Parameter monitor: nil writes every source channel; a monitor folds to
    ///   the two channels that mode produces.
    /// - Parameter sink: where the PCM goes. nil writes the cached WAV and
    ///   returns its URL; a sink receives the same bytes and no file is made.
    @discardableResult
    private func extractAudioCore(composition: DCPComposition,
                                  monitor: DCPAudioMonitor?,
                                  channelLimit: Int? = nil,
                                  bitsPerSample: Int = 16,
                                  onFormat: ((Int, Double, Double) -> Void)? = nil,
                                  sink: ((Data) -> Void)? = nil) throws -> URL? {
        guard let ffmpeg = resolvedFFmpeg else { throw ExtractError.ffmpegMissing }
        let soundSlots = composition.reels.compactMap { $0.sound }
        let sounds = soundSlots.filter { $0.filePath != nil }
        guard !sounds.isEmpty else {
            // Two very different faults used to share one sentence, and the
            // sentence described neither. A composition with no sound track is
            // a broken (or picture-only) DCP; a composition whose sound track
            // is *referenced but not shipped* is an ordinary Version File, and
            // telling its owner the package "has no sound asset on disk" sends
            // them looking for a fault that is not there.
            if soundSlots.isEmpty {
                throw ExtractError.noSoundTrack
            }
            throw ExtractError.soundNotInThisPackage
        }

        let dir = Self.cacheDirectory(for: composition)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let wavURL = dir.appendingPathComponent(
            monitor.map { Self.audioCacheFilename(for: composition, monitor: $0,
                                                  bitsPerSample: bitsPerSample) }
                ?? Self.discreteAudioCacheFilename(for: composition,
                                                   channelLimit: channelLimit,
                                                   bitsPerSample: bitsPerSample))
        // A scratch file of this pass's own. The slug alone kept two monitors
        // apart, but not two passes for the same one (a reload while the
        // first extraction runs, or the other app): they wrote one file, and
        // one could move the other's half-written file into the cache. The
        // `audio…raw` shape is what the cache sweep clears after a crash.
        let discreteSlug = channelLimit.map { "discrete-\($0)ch" } ?? "discrete"
        let rawURL = dir.appendingPathComponent(
            "audio-\(monitor?.cacheSlug ?? discreteSlug)-\(UUID().uuidString.lowercased()).raw")

        // How many channels this pass writes. A monitor always yields two. A
        // discrete pass writes what the source has — probed from the first reel
        // that actually carries sound, because a picture-only reel has no
        // channel count to offer and would otherwise decide the file's width.
        let channels: Int
        if monitor != nil {
            channels = 2
        } else {
            let probed = sounds.compactMap { $0.filePath }.lazy.compactMap { Self.channelCount(of: $0) }.first
            guard let probed, probed > 0 else {
                throw ExtractError.failed(String(localized: "The number of audio channels in this package could not be determined."))
            }
            // A limit narrower than the package keeps the first N; one wider
            // than it is not an error, because a room patched for eight
            // outputs may legitimately be fed a six-channel package.
            channels = min(probed, channelLimit ?? probed)
        }
        // 16-bit, but for a pass asked for the DCP's own 24 bits. A mix was
        // always 16-bit, "summed and scaled anyway": a stereo mix exported in
        // a 24-bit track then had its low eight bits empty. A sum of 24-bit
        // samples is worth 24 bits when the file is one to keep.
        let bytesPerSample = bitsPerSample == 24 ? 3 : 2
        let bytesPerFrame = channels * bytesPerSample
        // The scratch file exists only for the caching path. A streaming caller
        // is avoiding exactly this file.
        var rawHandle: FileHandle?
        if sink == nil {
            FileManager.default.createFile(atPath: rawURL.path, contents: nil)
            rawHandle = try FileHandle(forWritingTo: rawURL)
        }
        defer { try? rawHandle?.close() }
        defer { if sink == nil { try? FileManager.default.removeItem(at: rawURL) } }

        /// PCM bytes that have left so far: in the caching path, what follows
        /// the header in the scratch file.
        var emitted = 0
        /// One place the PCM leaves by, whichever mode this is.
        func emit(_ data: Data) {
            emitted += data.count
            if let sink { sink(data) } else { rawHandle?.write(data) }
        }

        var tempDecrypted: [URL] = []
        defer { tempDecrypted.forEach { try? FileManager.default.removeItem(at: $0) } }

        // Reel by reel, each windowed and padded to the reel's own length —
        // see DCPAudioTimeline for why the sound files' own lengths cannot be
        // the timeline.
        let plan = DCPAudioTimeline.plan(
            reels: composition.reels.map {
                (entryPoint: $0.sound?.entryPoint ?? 0,
                 soundDuration: ($0.sound?.filePath == nil) ? nil : $0.sound?.duration,
                 reelDuration: $0.durationEditUnits)
            },
            editRate: composition.editRate)

        // Announced from the PLAN, not from the sound files. A DCP's sound
        // assets do not agree with the reels they sit in — that is the whole
        // reason DCPAudioTimeline exists — and a bucket grid laid out from the
        // files' own lengths puts every later reel in the wrong place.
        onFormat?(channels,
                  Double(DCPAudioTimeline.sampleRate),
                  Double(plan.reduce(0) { $0 + $1.sampleFrames }) / Double(DCPAudioTimeline.sampleRate))

        // The caching path writes the WAV itself, header first: every reel is
        // padded or cut to exactly its planned length below, so the size of the
        // data is known before a sample is read. The scratch file is then
        // moved into place, where it used to be read back whole and copied
        // behind a header — for a 75-minute 5.1 feature a second pass over
        // 2.6 GB, between "Play this CPL" and the first sound (GitHub issue
        // cobaltfilms/AlphaSub#6).
        let plannedBytes = plan.reduce(0) {
            $0 + DCPAudioTimeline.byteCount(frames: $1.sampleFrames, channels: channels,
                                            bytesPerSample: bytesPerSample)
        }
        rawHandle?.write(Self.wavHeader(dataBytes: plannedBytes, channels: channels,
                                        sampleRate: 48_000, bitsPerSample: bytesPerSample * 8))

        /// Silence, in whole sample frames, written in blocks so a long
        /// picture-only reel does not build a multi-megabyte Data first.
        func writeSilence(frames: Int) {
            var remaining = DCPAudioTimeline.byteCount(frames: frames, channels: channels,
                                                       bytesPerSample: bytesPerSample)
            let block = Data(count: min(remaining, 1 << 20))
            while remaining > 0 {
                let n = min(remaining, block.count)
                emit(n == block.count ? block : block.prefix(n))
                remaining -= n
            }
        }

        for segment in plan {
            if cancelled { throw ExtractError.cancelled }
            let expected = DCPAudioTimeline.byteCount(frames: segment.sampleFrames, channels: channels,
                                                      bytesPerSample: bytesPerSample)
            guard expected > 0 else { continue }
            guard !segment.isSilent, let sound = composition.reels[segment.reelIndex].sound,
                  var path = sound.filePath else {
                // A reel with no sound of its own still occupies its length on
                // the timeline. Dropping it pulled every later reel earlier by
                // that much — silence is the only thing that keeps the rest of
                // the composition where the picture puts it.
                writeSilence(frames: segment.sampleFrames)
                continue
            }
            if let keyID = sound.keyID {
                guard let key = contentKeys[keyID] else {
                    throw ExtractError.failed(String(localized: "The sound track is encrypted and its content key is missing."))
                }
                // This pass's own, like the raw file above: it is deleted when
                // the pass ends, so a second pass on the same sound (a reload,
                // a re-read, the other app) must never read or remove it.
                let plainWAV = dir.appendingPathComponent(Self.decryptScratchName(for: sound))
                try decryptSoundMXF(at: path, key: key, to: plainWAV)
                tempDecrypted.append(plainWAV)
                path = plainWAV.path
            }
            // WAV to the pipe, not raw s16le: the minimal bundled ffmpeg
            // whitelists the wav muxer but not the raw-PCM ones ("Requested
            // output format 's16le' is not known"). The RIFF header is
            // stripped below so reels concatenate as raw PCM.
            //
            // `-ss` / `-t` (not a filter) apply the reel's window: both are
            // core options, so the minimal build still has them.
            var args = ["-y", "-hide_banner", "-nostdin", "-v", "error"]
            if segment.startSeconds > 0 {
                args += ["-ss", String(format: "%.6f", segment.startSeconds)]
            }
            args += ["-i", path, "-map", "0:a:0"]
            // No monitor: no volume, and a pan only when the width is being
            // narrowed — otherwise the channels stay exactly as they are.
            if let monitor {
                args += monitor.ffmpegArguments(sourceChannels: Self.channelCount(of: path))
            } else if let probed = Self.channelCount(of: path), probed != channels {
                // Wider: the first channels are kept. Narrower — a stereo
                // reel after a 5.1 one — used to go out at its own width into
                // the wider stream: two channels spread over six, three
                // times too fast, then silence to the end of the reel.
                args += ["-af", Self.channelSelectFilter(count: channels,
                                                         sourceChannels: min(probed, channels))]
            }
            args += ["-ar", "48000", "-t", String(format: "%.6f", segment.durationSeconds),
                     "-f", "wav", "-c:a", bytesPerSample == 3 ? "pcm_s24le" : "pcm_s16le", "pipe:1"]
            var headerBuffer = Data()
            var pastHeader = false
            var written = 0
            try runStreaming(ffmpeg: ffmpeg, args: args) { chunk in
                var payload = chunk
                if !pastHeader {
                    headerBuffer.append(chunk)
                    guard let dataStart = Self.riffDataOffset(in: headerBuffer) else { return }
                    pastHeader = true
                    payload = headerBuffer.subdata(in: dataStart..<headerBuffer.endIndex)
                    headerBuffer.removeAll()
                }
                // Hard-limited to the reel: `-t` is honoured to the sample by
                // ffmpeg in principle, but a rounding difference of a few
                // samples per reel is exactly how a multi-reel feature drifts.
                guard written < expected else { return }
                if written + payload.count > expected {
                    payload = payload.prefix(expected - written)
                }
                emit(payload)
                written += payload.count
            }
            guard pastHeader else { throw ExtractError.failed("no PCM data in \(path)") }
            // Short reel (a sound file that does not fill its reel, or one
            // ffmpeg ended a few samples early): pad rather than let the next
            // reel start early.
            if written < expected {
                writeSilence(frames: (expected - written) / bytesPerFrame)
                let remainder = (expected - written) % bytesPerFrame
                if remainder > 0 { emit(Data(count: remainder)) }
            }
        }
        // Streaming caller: the samples have already gone, there is nothing to
        // wrap in a header and no file to return.
        if sink != nil { return nil }

        try rawHandle?.close()
        rawHandle = nil

        // A header that promised another length would play the wrong sound
        // with no error: refuse it rather than cache it.
        guard emitted == plannedBytes else {
            throw ExtractError.failed("audio extraction wrote \(emitted) bytes, planned \(plannedBytes)")
        }
        // rename(2) replaces in one step: no moment without a cache file, and
        // a second pass finishing at the same time replaces rather than fails.
        guard rename(rawURL.path, wavURL.path) == 0 else {
            throw ExtractError.failed("could not move the extracted sound into the cache (errno \(errno))")
        }
        // Not after an export's own extraction: its job holds the composition
        // as it was queued, and pruning by that one would take the files of
        // the composition as it is now — the player's among them.
        if bytesPerSample != 3 { Self.pruneStaleAudioCaches(for: composition) }
        // A new feature-length WAV is the moment the cache grows: hold it to
        // its limits now rather than at the next launch.
        DispatchQueue.global(qos: .utility).async { Self.sweepCache(keeping: composition) }
        return wavURL
    }

    /// How many channels the first audio stream of `path` carries, via
    /// ffprobe. nil when ffprobe is missing or says nothing useful — the
    /// monitor treats that as "not probed" and keeps the old behaviour.
    ///
    /// One extra process per reel, measured in milliseconds against an
    /// extraction that reads gigabytes, and it is what lets the fold-down
    /// address channels by index instead of asking ffmpeg to name a layout it
    /// cannot name.
    static func channelCount(of path: String) -> Int? {
        guard let ffprobe = FFTool.ffprobe else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffprobe)
        p.arguments = ["-v", "error",
                       "-select_streams", "a:0",
                       "-show_entries", "stream=channels",
                       "-of", "default=nw=1:nk=1",
                       path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            return nil
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let n = Int(text.split(separator: "\n").first.map(String.init) ?? ""),
              n > 0 else { return nil }
        return n
    }

    /// The reel-0 sound input ffmpeg can read: the MXF path as-is when
    /// plaintext, or a freshly decrypted WAV when encrypted. `temp` is the
    /// decrypted file the caller must delete when done (decrypted essence
    /// must not persist on disk).
    private func plaintextSoundPath(composition: DCPComposition) throws -> (path: String?, temp: URL?) {
        guard let sound = composition.reels[0].sound, let path = sound.filePath else {
            return (nil, nil)
        }
        guard let keyID = sound.keyID else { return (path, nil) }
        guard let key = contentKeys[keyID] else {
            throw ExtractError.failed(String(localized: "The sound track is encrypted and its content key is missing."))
        }
        let out = Self.cacheDirectory(for: composition)
            .appendingPathComponent(Self.decryptScratchName(for: sound))
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try decryptSoundMXF(at: path, key: key, to: out)
        PrivateFiles.restrict(out)
        return (out.path, out)
    }

    /// A decrypted sound's scratch file, one per pass: named by the sound
    /// alone, two passes wrote, read and deleted one file. The writing
    /// process's id is in it, so the cache sweep can tell a pass that is
    /// still running from one a crash or a force quit ended
    /// (`decryptWriterIsGone`). The `decrypt-` shape is what the sweep looks
    /// for.
    static func decryptScratchName(for sound: DCPAssetRef,
                                   pid: Int32 = ProcessInfo.processInfo.processIdentifier) -> String {
        "decrypt-\(sound.uuid.uuidString.lowercased())-\(pid)-\(UUID().uuidString.lowercased()).wav"
    }

    /// Whether the process that wrote the decrypted file `name` in `folder`
    /// is no longer running. False when the name carries no process id (a
    /// name from before it did): the sweep's age rule decides those.
    ///
    /// Alive is not enough, because process ids are reused: the process
    /// running under that id must have started before the file was created.
    /// The executable is not compared — the two apps share this folder, and
    /// a pass running in the other one is just as alive.
    static func decryptWriterIsGone(_ name: String, in folder: URL) -> Bool {
        guard name.hasPrefix("decrypt-"), name.hasSuffix(".wav") else { return false }
        let parts = name.dropFirst("decrypt-".count).dropLast(".wav".count).split(separator: "-")
        // <sound uuid: 5 parts>-<pid>-<pass uuid: 5 parts>
        guard parts.count == 11, let pid = Int32(parts[5]), pid > 0 else { return false }
        guard let started = processStartDate(pid) else { return true }
        let url = folder.appendingPathComponent(name)
        guard let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate else {
            return false
        }
        // A second of slack: the two clocks are read at different precisions.
        return started.timeIntervalSince(created) > 1
    }

    /// When process `pid` started, or nil when no process has that id.
    static func processStartDate(_ pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid else { return nil }
        let start = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    /// Decrypts a SMPTE 429-6 encrypted sound MXF to a plaintext WAV using
    /// the bundled asdcp-unwrap (2 s for a feature-length track — it's a
    /// straight AES pass, no transcode).
    func decryptSoundMXF(at path: String, key: Data, to output: URL) throws {
        // A cancelled or failed run leaves part of the plaintext behind.
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: output) } }
        guard let unwrap = resolvedAsdcpUnwrap else {
            throw ExtractError.failed(String(localized: "The sound track is encrypted but the bundled asdcp-unwrap tool is missing."))
        }
        let keyHex = key.map { String(format: "%02x", $0) }.joined()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: unwrap)
        proc.arguments = ["-k", keyHex, path, output.path]
        // stdout unread goes nowhere; stderr is read to the end before the
        // wait, so a tool that says more than the pipe holds cannot stop
        // mid-write and hold this wait for ever — see MXFProbe.probe.
        let err = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = err
        try start(proc)
        let errorOutput = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        running.finished(proc)
        if cancelled { throw ExtractError.cancelled }
        guard proc.terminationStatus == 0,
              FileManager.default.fileExists(atPath: output.path) else {
            let tail = String(data: errorOutput, encoding: .utf8)?
                .split(separator: "\n").suffix(3).joined(separator: "\n") ?? ""
            throw ExtractError.failed(String(localized: "Decrypting the sound track failed. \(tail)"))
        }
        succeeded = true
    }

    /// Offset of the first byte AFTER the RIFF `data` chunk header — i.e.
    /// where raw PCM starts in a streamed WAV. nil until enough bytes have
    /// arrived. Walks chunks properly (fmt /LIST/fact… vary by writer).
    static func riffDataOffset(in data: Data) -> Data.Index? {
        guard data.count >= 12,
              data.prefix(4) == Data("RIFF".utf8),
              data.subdata(in: 8..<12) == Data("WAVE".utf8) else {
            // Not (yet) a RIFF header; wait for more bytes if short.
            return data.count >= 12 ? data.startIndex : nil
        }
        var offset = 12
        while offset + 8 <= data.count {
            let chunkID = data.subdata(in: offset..<(offset + 4))
            let sizeBytes = data.subdata(in: (offset + 4)..<(offset + 8))
            let chunkSize = sizeBytes.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
            if chunkID == Data("data".utf8) {
                return data.index(data.startIndex, offsetBy: offset + 8)
            }
            // Chunks are word-aligned.
            offset += 8 + Int(chunkSize) + (Int(chunkSize) % 2)
        }
        return nil
    }

    /// The largest PCM payload a plain RIFF WAV can describe: its size
    /// fields are 32 bits and the RIFF size counts 36 bytes of header too.
    static let plainWAVDataLimit = Int(UInt32.max) - 36

    /// The header of a PCM WAV holding `dataBytes` of samples: plain RIFF (44
    /// bytes) up to `plainWAVDataLimit`, RF64 (EBU Tech 3306, 80 bytes) past
    /// it.
    ///
    /// Past 4 GiB a RIFF header can only lie. Clamped, AVFoundation read a
    /// 5.0 GB 5.1 file as 7456 s instead of 8681 s, so sound and transport
    /// stopped without a word at 4 GiB — past about 124 minutes of 5.1 or 93
    /// of 7.1. RF64 carries the true sizes in a `ds64` chunk and is read at
    /// full length.
    static func wavHeader(dataBytes: Int, channels: Int, sampleRate: Int,
                          bitsPerSample: Int) -> Data {
        var header = Data()
        func append64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func append32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * blockAlign
        let rf64 = dataBytes > plainWAVDataLimit
        if rf64 {
            header.append(contentsOf: Array("RF64".utf8)); append32(.max)
            header.append(contentsOf: Array("WAVE".utf8))
            // ds64: RIFF size (the file less 8 bytes), data size, sample
            // frames, and an empty table.
            header.append(contentsOf: Array("ds64".utf8)); append32(28)
            append64(UInt64(72 + dataBytes)); append64(UInt64(dataBytes))
            append64(UInt64(blockAlign > 0 ? dataBytes / blockAlign : 0)); append32(0)
        } else {
            header.append(contentsOf: Array("RIFF".utf8)); append32(UInt32(36 + dataBytes))
            header.append(contentsOf: Array("WAVE".utf8))
        }
        header.append(contentsOf: Array("fmt ".utf8)); append32(16)
        append16(1); append16(UInt16(channels)); append32(UInt32(sampleRate))
        append32(UInt32(byteRate)); append16(UInt16(blockAlign))
        append16(UInt16(bitsPerSample))
        header.append(contentsOf: Array("data".utf8)); append32(rf64 ? .max : UInt32(dataBytes))
        return header
    }

    // MARK: Viewing proxy

    /// Decodes the picture (JPEG2000) into a 720p H.264 proxy with audio.
    /// Single-reel v1; multi-reel packages get the audio-only path for now.
    public func generateProxy(composition: DCPComposition,
                              limitSeconds: Double? = nil,
                              progress: @escaping (Double) -> Void) throws -> URL {
        guard let ffmpeg = resolvedFFmpeg else { throw ExtractError.ffmpegMissing }
        guard composition.reels.count == 1 else {
            throw ExtractError.failed(String(localized: "Multi-reel proxy generation is not supported yet — use Load DCP Audio for spotting."))
        }
        guard let picturePath = composition.reels[0].picture?.filePath else {
            throw ExtractError.noAsset("picture")
        }
        if composition.reels[0].picture?.keyID != nil {
            throw ExtractError.failed(String(localized: "The picture is encrypted — a viewing proxy can't be built (ffmpeg can't decrypt DCP essence). Real-time playback on Apple Silicon plays it directly."))
        }
        let (soundPath, tempSound) = try plaintextSoundPath(composition: composition)
        defer { if let tempSound { try? FileManager.default.removeItem(at: tempSound) } }

        let dir = Self.cacheDirectory(for: composition)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let proxyURL = dir.appendingPathComponent("proxy.mp4")
        // Written under another name and moved into place: `cachedProxyURL`
        // only asks whether the file exists, so a proxy cut short by a cancel
        // or a failure was handed back as finished from then on.
        let partialURL = dir.appendingPathComponent("proxy-partial.mp4")
        try? FileManager.default.removeItem(at: partialURL)

        var args = ["-y", "-hide_banner", "-nostdin",
                    "-i", picturePath]
        if let soundPath { args += ["-i", soundPath] }
        args += ["-map", "0:v:0"]
        if let soundPath {
            // Same layout trap as `extractAudio`: `-ac 2` cannot fold a
            // 16-channel Bv2.1 bed, and the whole proxy fails with it.
            args += ["-map", "1:a:0"]
            args += DCPAudioMonitor.foldDownMatrix(channels: Self.channelCount(of: soundPath) ?? 0)
                .map { ["-af", $0] } ?? ["-ac", "2"]
            args += ["-c:a", "aac", "-b:a", "192k"]
        }
        args += ["-vf", "scale=-2:720",
                 "-c:v", "h264_videotoolbox", "-b:v", "6M",
                 "-movflags", "+faststart",
                 "-progress", "pipe:1", "-v", "error"]
        if let limitSeconds { args += ["-t", String(limitSeconds)] }
        args += [partialURL.path]

        var totalSeconds = Double(composition.reels[0].durationEditUnits) / composition.editRate
        if let limitSeconds { totalSeconds = min(totalSeconds, limitSeconds) }
        var buffer = Data()
        defer { try? FileManager.default.removeItem(at: partialURL) }
        try runStreaming(ffmpeg: ffmpeg, args: args) { chunk in
            buffer.append(chunk)
            // -progress emits key=value lines; out_time_us tracks position.
            while let range = buffer.range(of: Data("\n".utf8)) {
                let line = String(data: buffer.subdata(in: buffer.startIndex..<range.lowerBound),
                                  encoding: .utf8) ?? ""
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                if line.hasPrefix("out_time_us="), let us = Double(line.dropFirst("out_time_us=".count)),
                   totalSeconds > 0 {
                    progress(min(us / 1_000_000 / totalSeconds, 0.999))
                }
            }
        }
        try? FileManager.default.removeItem(at: proxyURL)
        try FileManager.default.moveItem(at: partialURL, to: proxyURL)
        progress(1)
        return proxyURL
    }

    // MARK: Process plumbing

    public func cancel() {
        running.cancel()
    }

    /// Launches `proc` unless a cancel came first, and ends it at once if one
    /// lands while it is being launched.
    private func start(_ proc: Process) throws {
        do { try running.start(proc) } catch is CancellationError { throw ExtractError.cancelled }
    }

    /// Runs a tool and hands its stdout to `onStdout` as it comes: every byte
    /// once, in order, from one thread at a time, and all of it before this
    /// returns — the callers keep plain state in the closure. stdout is read
    /// by a `PipeDrain`, stderr here to its end; both are read while the tool
    /// runs, so neither pipe can fill and stop it.
    func runStreaming(ffmpeg: String, args: [String],
                      onStdout: @escaping (Data) -> Void) throws {
        if cancelled { throw ExtractError.cancelled }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = args
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        try start(proc)
        let stdout = PipeDrain(out.fileHandleForReading, onChunk: onStdout)
        let stderrData = err.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        running.finished(proc)
        // Not a readabilityHandler cleared here and the rest read with
        // readToEnd(): clearing it does not wait for a call already running,
        // and the rest then reached onStdout on this thread while the last
        // chunk still was on the handler's.
        stdout.wait()
        if cancelled { throw ExtractError.cancelled }
        guard proc.terminationStatus == 0 else {
            let tail = String(data: stderrData, encoding: .utf8)?
                .split(separator: "\n").suffix(4).joined(separator: "\n") ?? ""
            throw ExtractError.failed(tail)
        }
    }
}
