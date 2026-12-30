import Foundation

// MARK: - What DCI lets a picture track file be
//
// Three separate constraints get conflated whenever DCP authoring goes wrong,
// so they are three separate types here:
//
//   * the CONTAINER — 2048x1080 or 4096x2160, the projector's addressable
//     canvas, which the essence must fit inside and touch on at least one axis;
//   * the ASPECT — where the picture sits in that container (Flat, Scope, Full),
//     which is a crop of the container, not a scale of it;
//   * the BIT BUDGET — 250 Mb/s spread over one second of frames, which is a
//     per-frame byte ceiling that falls as the frame rate rises.
//
// A "1998x1080 Scope DCP" is not a thing, and neither is a 25 fps package at
// the 24 fps byte ceiling; both are rejected here rather than at the lab.

/// The projector canvas a package targets.
public enum DCIContainer: String, CaseIterable, Sendable, Codable {
    case k2
    case k4

    public var size: (width: Int, height: Int) {
        switch self {
        case .k2: return (2048, 1080)
        case .k4: return (4096, 2160)
        }
    }

    /// ISDCF's resolution tag, as it appears in a DCP name.
    public var namingTag: String {
        switch self {
        case .k2: return "2K"
        case .k4: return "4K"
        }
    }

    /// The container a source of this size wants, choosing 4K only when the
    /// source genuinely carries more than 2K of detail on either axis.
    public static func fitting(width: Int, height: Int) -> DCIContainer {
        (width > 2048 || height > 1080) ? .k4 : .k2
    }
}

/// Where the image sits inside the container.
public enum DCIAspect: String, CaseIterable, Sendable, Codable {
    /// 1.85:1 — pillarboxed inside the container.
    case flat
    /// 2.39:1 — letterboxed inside the container.
    case scope
    /// The whole container, 1.90:1 at 2K.
    case full

    public var ratio: Double {
        switch self {
        case .flat: return 1998.0 / 1080.0
        case .scope: return 2048.0 / 858.0
        case .full: return 2048.0 / 1080.0
        }
    }

    /// ISDCF's aspect tag.
    public var namingTag: String {
        switch self {
        case .flat: return "F"
        case .scope: return "S"
        case .full: return "C"
        }
    }

    /// The essence size for this aspect in `container`.
    public func size(in container: DCIContainer) -> (width: Int, height: Int) {
        switch (self, container) {
        case (.flat, .k2): return (1998, 1080)
        case (.scope, .k2): return (2048, 858)
        case (.full, .k2): return (2048, 1080)
        case (.flat, .k4): return (3996, 2160)
        case (.scope, .k4): return (4096, 1716)
        case (.full, .k4): return (4096, 2160)
        }
    }

    /// The aspect whose ratio is closest to a source's, so an arbitrary video
    /// lands in the container a projectionist would have chosen for it.
    public static func closest(toRatio ratio: Double) -> DCIAspect {
        allCases.min(by: { abs($0.ratio - ratio) < abs($1.ratio - ratio) }) ?? .flat
    }
}

/// A frame rate a DCP may declare.
///
/// Deliberately a closed set. 23.976 is the most common thing a source arrives
/// at and the most common thing to wave through, and it is not a DCI rate: a
/// package claiming 24 while carrying 23.976-timed material drifts a frame
/// every 42 seconds against its own sound. Conforming the source is a decision
/// with consequences, so it is one the caller has to make out loud.
public enum DCIFrameRate: Int, CaseIterable, Sendable, Codable {
    case fps24 = 24
    case fps25 = 25
    case fps30 = 30
    case fps48 = 48
    case fps50 = 50
    case fps60 = 60

    public var value: Int { rawValue }

    /// DCI's ceiling for a picture track, in bits per second — the same at
    /// every frame rate and resolution.
    public static let maximumBitRate = 250_000_000

    /// DCI's 250 Mb/s ceiling, as bytes for one frame at this rate.
    public var maximumFrameBytes: Int { frameBytes(atBitRate: Self.maximumBitRate) }

    /// DCI's second ceiling: one colour component of a picture, in bits per
    /// second — the same at every frame rate, like the first.
    public static let maximumComponentBitRate = 200_000_000

    /// That ceiling as bytes of one frame at this rate, tile-part headers
    /// included: 1,041,666 at 24 fps, 520,833 at 48 (DCI DCSS §4.4).
    public var maximumComponentBytes: Int { Self.maximumComponentBitRate / 8 / rawValue }

    /// Bytes for one frame of a picture running at `bitRate` bits per
    /// second. A rate over DCI's ceiling is held to it.
    public func frameBytes(atBitRate bitRate: Int) -> Int {
        min(max(1, bitRate), Self.maximumBitRate) / 8 / rawValue
    }

    /// Rates a 4K package may use. ST 428-1 tops 4K out at 30 fps; the
    /// high-frame-rate cases are 2K-only.
    public static let fourKRates: [DCIFrameRate] = [.fps24, .fps25, .fps30]

    public func isAllowed(in container: DCIContainer) -> Bool {
        container == .k2 || Self.fourKRates.contains(self)
    }

    /// The nearest legal rate to a source's, and whether that is a real match
    /// or a conform the caller is being asked to accept.
    public static func nearest(to fps: Double) -> (rate: DCIFrameRate, exact: Bool) {
        let best = allCases.min(by: { abs(Double($0.rawValue) - fps) < abs(Double($1.rawValue) - fps) }) ?? .fps24
        return (best, abs(Double(best.rawValue) - fps) < 0.001)
    }
}

/// The complete description of a picture essence to be authored.
public struct DCIProfile: Sendable, Codable, Equatable {
    public var container: DCIContainer
    public var aspect: DCIAspect
    public var frameRate: DCIFrameRate
    /// Bits per component. DCI says 12 and means it; the field exists so a
    /// mezzanine wrap can say otherwise rather than lie.
    public var bitDepth: Int

    public init(container: DCIContainer,
                aspect: DCIAspect,
                frameRate: DCIFrameRate,
                bitDepth: Int = 12) {
        self.container = container
        self.aspect = aspect
        self.frameRate = frameRate
        self.bitDepth = bitDepth
    }

    public var size: (width: Int, height: Int) { aspect.size(in: container) }
    public var maximumFrameBytes: Int { frameRate.maximumFrameBytes }

    /// Uncompressed bytes of one frame at this geometry and depth — the
    /// numerator of the compression ratio a rate-controlled encode needs.
    public var uncompressedFrameBytes: Int {
        let (w, h) = size
        return w * h * 3 * ((bitDepth + 7) / 8)
    }

    public var isFourK: Bool { container == .k4 }

    /// Anything about this profile a projector or a lab would reject.
    public var conformanceProblems: [String] {
        var problems: [String] = []
        if !frameRate.isAllowed(in: container) {
            problems.append(String(localized: "A 4K package can't run at \(frameRate.value) fps — DCI allows 24, 25 and 30."))
        }
        if bitDepth != 12 {
            problems.append(String(localized: "A DCI package is 12-bit; this one says \(bitDepth)."))
        }
        return problems
    }
}
