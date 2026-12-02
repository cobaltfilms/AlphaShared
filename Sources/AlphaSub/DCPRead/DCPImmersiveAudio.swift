import Foundation
import ASDCPBridge

// MARK: - Immersive audio: carried, never rendered
//
// A DCP's immersive track rides ALONGSIDE the PCM bed as its own auxiliary
// asset. It is sound, and it is not the main sound track file: it has no
// channel count, cannot be routed or monitored, and turning its objects into
// speaker feeds needs a renderer nobody here has a licence for.
//
// So this reads. It says what the track is, what it declares about itself, and
// whether the composition around it agrees — enough to identify a package,
// place the asset in a reel, check a CPL and carry the track through a rewrap
// intact. It never claims the content has been listened to, because it has
// not, and a proxy render of our own would be a number nobody could sign off.

public enum DCPImmersiveAudioKind: String, Sendable, Codable, Equatable {
    /// SMPTE-wrapped Dolby Atmos, carried as D-Cinema data. What most "Atmos
    /// DCPs" in the field actually are.
    case dolbyAtmos
    /// SMPTE ST 2067-201 Immersive Audio Bitstream.
    case iab

    public var label: String {
        switch self {
        case .dolbyAtmos: return "Dolby Atmos"
        case .iab: return "IAB"
        }
    }
}

/// What a track file holds, coarsely enough to decide what the app can do
/// with it.
public enum DCPEssenceKind: Int, Sendable, Equatable {
    case unknown = 0
    case picture = 1
    case sound = 2
    case timedText = 3
    case dolbyAtmos = 4
    case iab = 5
    case data = 6

    public var immersiveAudio: DCPImmersiveAudioKind? {
        switch self {
        case .dolbyAtmos: return .dolbyAtmos
        case .iab: return .iab
        default: return nil
        }
    }
}

public enum DCPImmersiveAudio {

    /// The essence a track file actually holds, read from the container.
    ///
    /// This replaces sniffing asdcp-info's essence-type sentence for the word
    /// "atmos". That worked, and it worked by accident: it depended on a
    /// human-readable string that no standard fixes and that says nothing at
    /// all about an IAB track.
    public static func essenceKind(of url: URL) -> DCPEssenceKind {
        var err = [CChar](repeating: 0, count: 256)
        let raw = url.path.withCString { asdcpb_essence_kind($0, &err, 256) }
        return DCPEssenceKind(rawValue: Int(raw)) ?? .unknown
    }

    public static func kind(of url: URL) -> DCPImmersiveAudioKind? {
        essenceKind(of: url).immersiveAudio
    }

    // MARK: What the track declares

    public struct AtmosInfo: Sendable, Equatable {
        public var editRateNum: Int
        public var editRateDen: Int
        public var durationFrames: Int
        /// The bitstream's own ceilings. `nil` where the container does not
        /// state them — an older writer may not.
        public var maximumChannelCount: Int?
        public var maximumObjectCount: Int?
        /// Which frame of the immersive track lines up with the picture's
        /// first frame of action. Not a duration: getting it wrong offsets the
        /// whole immersive mix against the picture.
        public var firstFrame: Int
        public var coderVersion: Int?
        /// UUID of the Atmos project the bitstream came from — the thing that
        /// says two packages carry the same mix.
        public var projectID: String?
        public var isEncrypted: Bool

        public var editRate: Double {
            editRateDen > 0 ? Double(editRateNum) / Double(editRateDen) : 0
        }
        public var durationSeconds: Double {
            editRate > 0 ? Double(durationFrames) / editRate : 0
        }
    }

    /// What an IAB track declares. Deliberately thin: an IAB bitstream's
    /// objects and bed are inside the essence, and reading them out is a
    /// renderer's job, not a probe's.
    public struct IABInfo: Sendable, Equatable {
        public var editRateNum: Int
        public var editRateDen: Int
        public var frameCount: Int
        public var isEncrypted: Bool

        public var editRate: Double {
            editRateDen > 0 ? Double(editRateNum) / Double(editRateDen) : 0
        }
        public var durationSeconds: Double {
            editRate > 0 ? Double(frameCount) / editRate : 0
        }
    }

    public enum ProbeError: LocalizedError {
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .failed(let message):
                return String(localized: "The immersive audio track couldn't be read: \(message)")
            }
        }
    }

    public static func probeAtmos(at url: URL) throws -> AtmosInfo {
        var info = ASDCPBAtmosInfo()
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { asdcpb_probe_atmos($0, &info, &err, 512) }
        guard status == 0 else { throw ProbeError.failed(String(cString: err)) }

        let project = withUnsafeBytes(of: info.atmosID) { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            let text = String(cString: base.assumingMemoryBound(to: CChar.self))
            return text.isEmpty ? nil : text
        }
        return AtmosInfo(editRateNum: Int(info.editRateNum),
                         editRateDen: Int(info.editRateDen),
                         durationFrames: Int(info.containerDuration),
                         maximumChannelCount: info.maxChannelCount >= 0 ? Int(info.maxChannelCount) : nil,
                         maximumObjectCount: info.maxObjectCount >= 0 ? Int(info.maxObjectCount) : nil,
                         firstFrame: Int(info.firstFrame),
                         coderVersion: info.atmosVersion >= 0 ? Int(info.atmosVersion) : nil,
                         projectID: project,
                         isEncrypted: info.isEncrypted != 0)
    }

    public static func probeIAB(at url: URL) throws -> IABInfo {
        var info = ASDCPBIABInfo()
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { asdcpb_probe_iab($0, &info, &err, 512) }
        guard status == 0 else { throw ProbeError.failed(String(cString: err)) }
        return IABInfo(editRateNum: Int(info.editRateNum),
                       editRateDen: Int(info.editRateDen),
                       frameCount: Int(info.frameCount),
                       isEncrypted: info.isEncrypted != 0)
    }

    // MARK: What a composition should be checked for

    /// Whether the immersive track lines up with the composition it sits in.
    ///
    /// The two faults worth catching are the ones a projector finds: an edit
    /// rate that disagrees with the picture, and a duration that does not
    /// cover the reel. Both make a package that validates structurally and
    /// plays wrong.
    public static func mismatches(atmos: AtmosInfo,
                                  reelDurationFrames: Int,
                                  compositionEditRate: Double) -> [String] {
        var problems: [String] = []
        if atmos.editRate > 0, compositionEditRate > 0,
           abs(atmos.editRate - compositionEditRate) > 0.001 {
            problems.append(String(localized:
                "The immersive audio track runs at \(Int(atmos.editRate.rounded())) fps and the composition at \(Int(compositionEditRate.rounded())) fps."))
        }
        if reelDurationFrames > 0, atmos.durationFrames > 0,
           atmos.durationFrames < reelDurationFrames {
            problems.append(String(localized:
                "The immersive audio track is \(atmos.durationFrames) frames and the reel is \(reelDurationFrames)."))
        }
        return problems
    }
}
