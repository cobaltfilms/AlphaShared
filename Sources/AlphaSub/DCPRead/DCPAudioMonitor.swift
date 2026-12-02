import Foundation

// MARK: - What you hear while monitoring a DCP
//
// A DCP's sound is 5.1, 7.1 or 16-channel MCA. A Mac usually has two speakers.
// Until now the extractor answered that with a bare `-ac 2`, which hands the
// choice to ffmpeg's default downmix matrix and gives you no way to ask a
// different question — and the questions a mastering room actually asks are
// specific:
//
//   * "is the dialogue in sync with the subtitle?" → listen to C alone, where
//     the dialogue is. A downmix buries it under music and effects.
//   * "is anything in the surrounds?" → solo Ls or Rs.
//   * "what will a stereo-fold-down cinema hear?" → the downmix.
//
// So the monitor is a first-class setting rather than a constant. It is
// deliberately a *monitoring* control: it changes what the operator hears and
// nothing that is written into a package.
//
// CHANNEL ORDER is the ST 429-2 / ST 428-12 D-Cinema order — L R C LFE Ls Rs
// (then Lss/Rss or Lrs/Rrs for 7.1). Centre is channel 3, one-based. This is
// NOT the WAV/SMPTE-agnostic order some tools assume, and getting it wrong
// means soloing "dialogue" and hearing the LFE.

public struct DCPAudioMonitor: Equatable, Sendable, Codable {

    public enum Mode: String, CaseIterable, Sendable, Codable, Identifiable {
        /// ffmpeg's default fold-down of every channel to two. What a stereo
        /// listener in a cinema with no surrounds would hear.
        case stereoDownmix
        /// Channels 1 and 2 taken discretely, with no fold-down — the L/R
        /// music-and-effects bed without C, LFE or surrounds folded in.
        case frontLeftRight
        /// Channel 3 (C) to both ears: the dialogue channel on its own.
        case centre
        /// One channel, chosen by number, to both ears.
        case soloChannel

        public var id: String { rawValue }
    }

    public var mode: Mode
    /// One-based channel for `.soloChannel`. Ignored by the other modes.
    public var soloChannel: Int
    /// Monitoring trim in dB. Does not touch the package — only playback.
    public var gainDB: Double

    public init(mode: Mode = .stereoDownmix, soloChannel: Int = 3, gainDB: Double = 0) {
        self.mode = mode
        self.soloChannel = soloChannel
        self.gainDB = gainDB
    }

    public static let `default` = DCPAudioMonitor()

    /// True when this is exactly what the extractor did before the setting
    /// existed. Used to keep the legacy cache filename, so upgrading does not
    /// silently invalidate every already-extracted WAV on the machine.
    public var isLegacyDefault: Bool {
        mode == .stereoDownmix && gainDB == 0
    }

    // MARK: Cache identity
    //
    // The extracted WAV is cached per composition. Two different monitors
    // produce two different WAVs, so the mode has to be part of the filename
    // — otherwise changing it appears to do nothing, because the stale file
    // is still on disk and still matches. That failure is silent and would
    // read as "the setting is broken".

    /// Short, stable, filesystem-safe slug. Never localise this.
    public var cacheSlug: String {
        var parts: [String] = []
        switch mode {
        case .stereoDownmix:  parts.append("dmx")
        case .frontLeftRight: parts.append("lr")
        case .centre:         parts.append("c")
        case .soloChannel:    parts.append("ch\(soloChannel)")
        }
        if gainDB != 0 {
            // "+3.0" / "-6.5" → "p3.0" / "m6.5": no sign characters in a
            // filename, and a fixed decimal so 3 and 3.0 cannot produce two
            // caches of the same thing.
            parts.append(String(format: "%@%.1f", gainDB < 0 ? "m" : "p", abs(gainDB)))
        }
        return parts.joined(separator: "-")
    }

    public var cacheFilename: String {
        isLegacyDefault ? "audio.wav" : "audio-\(cacheSlug).wav"
    }

    // MARK: ffmpeg

    /// The per-input arguments that realise this monitor.
    ///
    /// `pan` and `volume` are both on the bundled ffmpeg's filter whitelist
    /// (`scripts/build-ffmpeg-lgpl.sh`). If that list is ever trimmed, this
    /// silently produces "no such filter" at runtime rather than at build
    /// time — the same trap that broke transcription in 1.5.5.
    ///
    /// Every mode yields **two** channels, because the WAV writer downstream
    /// writes a stereo header. A mode that produced a different count would
    /// write a file whose header lies about its contents.
    public var ffmpegArguments: [String] { ffmpegArguments(sourceChannels: nil) }

    /// As above, told how many channels the source actually has.
    ///
    /// This parameter exists because of a real failure on Bv2.1 packages. A
    /// 16-channel MCA sound track declares a layout ffmpeg cannot name —
    /// `FL+FR+FC+LFE+SL+SR+UNK+UNK+…` — and `-ac 2` routes through swresample,
    /// which refuses an unknown layout outright:
    ///
    ///     Input channel layout '16 channels (FL+FR+…+UNK)' is not supported
    ///     Could not open encoder before EOF
    ///     Nothing was written into output file
    ///
    /// So the whole extraction failed, and the operator was told the DCP's
    /// audio could not be read — about a package that is perfectly valid and
    /// that easyDCP plays. The other three modes never hit it because `pan`
    /// addresses channels **by index** and never asks what the layout is
    /// called. The fold-down now does the same.
    ///
    /// The matrix is the ITU-R BS.775 fold-down (−3 dB centre and surrounds,
    /// LFE dropped) applied to the ST 429-2 bed, which is also what ffmpeg's
    /// default would have produced had it been willing to run at all.
    ///
    /// `sourceChannels` nil means "not probed": the old `-ac 2` is used, since
    /// guessing a matrix for an unknown channel count could silently drop the
    /// dialogue channel, and being told the extraction failed beats being
    /// handed a file with no dialogue in it.
    public func ffmpegArguments(sourceChannels: Int?) -> [String] {
        var filters: [String] = []
        switch mode {
        case .stereoDownmix:
            if let n = sourceChannels, let pan = Self.foldDownMatrix(channels: n) {
                filters.append(pan)
            }
        case .frontLeftRight:
            filters.append("pan=stereo|c0=c0|c1=c1")
        case .centre:
            filters.append("pan=stereo|c0=c2|c1=c2")
        case .soloChannel:
            let zeroBased = max(0, soloChannel - 1)
            filters.append("pan=stereo|c0=c\(zeroBased)|c1=c\(zeroBased)")
        }
        if gainDB != 0 {
            filters.append(String(format: "volume=%.2fdB", gainDB))
        }

        var args: [String] = []
        if filters.isEmpty {
            args += ["-ac", "2"]
        } else {
            args += ["-af", filters.joined(separator: ",")]
        }
        return args
    }

    /// A `pan` fold-down to stereo for a source of `channels` channels, in
    /// ST 429-2 order. Returns nil when the count is not one we can address
    /// safely — referencing `c4` on a two-channel file is an ffmpeg error, not
    /// a quiet no-op.
    static func foldDownMatrix(channels: Int) -> String? {
        switch channels {
        case ..<1:
            return nil
        case 1:
            return "pan=stereo|c0=c0|c1=c0"
        case 2:
            return "pan=stereo|c0=c0|c1=c1"
        case 3...5:
            // L R C (+LFE, +Ls) — fold the centre in, leave the rest.
            return "pan=stereo|c0=c0+0.707*c2|c1=c1+0.707*c2"
        default:
            // 5.1 bed and everything above it: L R C LFE Ls Rs. Channels past
            // the sixth are accessibility and MCA extras (HI, VI-N, sign
            // language) that must never appear in a monitoring fold-down.
            return "pan=stereo|c0=c0+0.707*c2+0.707*c4|c1=c1+0.707*c2+0.707*c5"
        }
    }

    // MARK: Naming the channels

    /// D-Cinema channel labels in ST 429-2 order, one-based.
    ///
    /// Beyond 6 the layout depends on the soundfield group (7.1 DS uses
    /// Lrs/Rrs, SDDS uses Lc/Rc), so anything past the 5.1 bed is named
    /// generically rather than guessed — a wrong label is worse than none.
    public static func channelLabel(_ oneBased: Int) -> String {
        switch oneBased {
        case 1: return "L"
        case 2: return "R"
        case 3: return "C"
        case 4: return "LFE"
        case 5: return "Ls"
        case 6: return "Rs"
        case 7: return "HI"
        case 8: return "VI-N"
        default: return "Ch \(oneBased)"
        }
    }
}
