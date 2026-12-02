import Foundation

// MARK: - Meter ballistics
//
// A meter is not a level readout. The number arriving from the audio thread
// jumps thousands of times a second; what an operator can actually read is a
// bar that snaps up instantly and falls back at a fixed, known rate, with the
// recent maximum parked above it. Those rates ARE the instrument — two meters
// showing the same audio with different ballistics disagree, and only one of
// them is telling you what a projectionist will hear.
//
// This is the part worth testing, so it is a plain value type with an explicit
// clock: no audio, no timers, no UI. The engine feeds it, a view draws it.

/// One channel's meter state.
public struct ChannelMeter: Sendable, Equatable {

    /// Bottom of the scale. Everything quieter reads as this rather than as
    /// −infinity, so a view never has to special-case silence when it maps a
    /// level to a bar height.
    public static let floorDB: Double = -60

    /// Fall rate of the bar. 20 dB/s is the broadcast digital-meter
    /// convention: slow enough to read, fast enough not to lie about a gap.
    public var decayDBPerSecond: Double = 20

    /// How long the peak marker sits before it starts falling.
    public var peakHoldSeconds: Double = 2.0

    /// Fall rate of the peak marker once its hold expires.
    public var peakDecayDBPerSecond: Double = 12

    /// Current bar level, dBFS, never below `floorDB`.
    public private(set) var levelDB: Double = ChannelMeter.floorDB

    /// The held maximum — the little mark above the bar.
    public private(set) var peakDB: Double = ChannelMeter.floorDB

    /// Seconds the current peak has been held.
    public private(set) var peakAge: Double = 0

    /// Sticky: set the moment a sample reaches full scale and stays set until
    /// `resetClip()`. An over that flashes for 40 ms and vanishes is an over
    /// nobody saw, and this is the one thing on the meter that must not be
    /// missable.
    public private(set) var isClipped = false

    /// Consecutive full-scale samples seen, for callers that want the stricter
    /// "three in a row" definition of a clip rather than a single sample.
    public private(set) var consecutiveFullScaleSamples = 0

    public init() {}

    /// Feed one buffer's worth of measurements.
    ///
    /// - Parameters:
    ///   - peak: largest absolute sample in the buffer.
    ///   - deltaTime: seconds of audio the buffer represents. Decay is applied
    ///     over this, so the fall rate stays correct whatever the buffer size —
    ///     tying decay to buffer COUNT instead is why meters change behaviour
    ///     when the device buffer size changes.
    public mutating func update(peak: Float, deltaTime: Double) {
        if peak >= 1.0 {
            isClipped = true
            consecutiveFullScaleSamples += 1
        } else {
            consecutiveFullScaleSamples = 0
        }

        let peakDBFS = peak > 0 ? 20 * log10(Double(peak)) : ChannelMeter.floorDB

        // Attack is instantaneous. A meter that ramps up misses exactly the
        // transient you are watching for.
        if peakDBFS >= levelDB {
            levelDB = peakDBFS
        } else {
            levelDB = max(peakDBFS, levelDB - decayDBPerSecond * max(0, deltaTime))
        }
        levelDB = max(ChannelMeter.floorDB, min(levelDB, 120))

        if peakDBFS >= peakDB {
            peakDB = peakDBFS
            peakAge = 0
        } else {
            peakAge += max(0, deltaTime)
            if peakAge > peakHoldSeconds {
                peakDB = max(levelDB, peakDB - peakDecayDBPerSecond * max(0, deltaTime))
            }
        }
        peakDB = max(ChannelMeter.floorDB, min(peakDB, 120))
    }

    /// Let the meter fall with no new audio — playback paused, or a buffer
    /// that never arrived. Without this a paused transport leaves the bars
    /// frozen at whatever was playing, which reads as "still playing".
    public mutating func idle(deltaTime: Double) {
        update(peak: 0, deltaTime: deltaTime)
    }

    public mutating func resetClip() {
        isClipped = false
        consecutiveFullScaleSamples = 0
    }

    /// Level as 0...1 across `floorDB`...0 dBFS, for a bar height.
    public var normalizedLevel: Double { ChannelMeter.normalize(levelDB) }

    /// Held peak as 0...1 on the same scale.
    public var normalizedPeak: Double { ChannelMeter.normalize(peakDB) }

    /// Map dBFS onto 0...1 across the meter's scale.
    ///
    /// Linear in decibels, which is what makes the tick ladder evenly spaced.
    /// Anything above 0 dBFS pins at 1 — there is no room above full scale on
    /// the scale, and the clip indicator is what reports it instead.
    public static func normalize(_ dB: Double) -> Double {
        guard dB > floorDB else { return 0 }
        return min(1, (dB - floorDB) / (0 - floorDB))
    }
}

/// A meter per channel, updated together.
public struct MeterBank: Sendable, Equatable {
    public private(set) var channels: [ChannelMeter]

    public init(channelCount: Int) {
        channels = Array(repeating: ChannelMeter(), count: max(0, channelCount))
    }

    public var channelCount: Int { channels.count }

    /// Resize, keeping the state of channels that still exist. A track change
    /// from 6 to 8 channels should not blank the meters that carry over.
    public mutating func setChannelCount(_ n: Int) {
        let n = max(0, n)
        guard n != channels.count else { return }
        if n < channels.count {
            channels.removeLast(channels.count - n)
        } else {
            channels.append(contentsOf: Array(repeating: ChannelMeter(), count: n - channels.count))
        }
    }

    public mutating func update(peaks: [Float], deltaTime: Double) {
        for index in channels.indices {
            channels[index].update(peak: index < peaks.count ? peaks[index] : 0,
                                   deltaTime: deltaTime)
        }
    }

    public mutating func idle(deltaTime: Double) {
        for index in channels.indices { channels[index].idle(deltaTime: deltaTime) }
    }

    public mutating func resetClips() {
        for index in channels.indices { channels[index].resetClip() }
    }

    /// True while any channel is holding a clip.
    public var hasClip: Bool { channels.contains { $0.isClipped } }
}
