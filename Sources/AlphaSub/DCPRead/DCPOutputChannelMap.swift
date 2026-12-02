import Foundation

// MARK: - Which package channel leaves by which output
//
// A DCP's sound is in SMPTE ST 429-2 order — L R C LFE Ls Rs — and almost
// nothing downstream of a mastering room is. The common case, and the one this
// exists for: a Blackmagic card embeds the six channels into SDI, the SDI is
// split into a Teranex, the Teranex puts them out over HDMI, and HDMI's 5.1
// carries LFE in slot 3 and centre in slot 4. Send SMPTE order into that chain
// and the dialogue comes out of the subwoofer.
//
// Resolve and easyDCP both solve it the same way — the software doing the
// playback patches the outputs — so this does too, rather than pretending the
// hardware will sort itself out.
//
// The map is stated as OUTPUT SLOT -> SOURCE CHANNEL: "what feeds this
// output", not "where does this channel go". For a plain swap the two readings
// are the same, but they stop agreeing the moment a source is dropped or sent
// to two places, and the output's point of view is the one that can always
// answer.

public struct DCPOutputChannelMap: Equatable, Sendable, Codable {

    /// One entry per output slot, in order. The value is the ONE-BASED source
    /// channel that feeds it; nil is silence.
    public internal(set) var assignments: [Int?]

    public init(assignments: [Int?]) {
        self.assignments = assignments
    }

    /// An identity map of `count` channels: output n carries source n.
    public init(identity count: Int) {
        assignments = (1...max(1, count)).map { $0 }
    }

    // Presets used to live here as an enum over raw channel numbers, with
    // its own "swap centre and LFE". `DCPChannelLayout` now expresses the same
    // thing over ROLES, and two implementations of one swap is precisely the
    // drift this file's comments keep warning about — so there is one, and it
    // is the one that knows what a channel means.

    // MARK: Shape

    public var outputChannelCount: Int { assignments.count }

    /// The highest source channel this map reads, which is how many channels
    /// have to be extracted from the package. Nothing above it is ever heard,
    /// so nothing above it needs decoding — the difference between a 6-channel
    /// extraction and a 16-channel one on a Bv2.1 package.
    public var requiredSourceChannels: Int {
        assignments.compactMap { $0 }.max() ?? 0
    }

    public func sourceChannel(forOutput slot: Int) -> Int? {
        guard assignments.indices.contains(slot) else { return nil }
        return assignments[slot]
    }

    public mutating func setSource(_ channel: Int?, forOutput slot: Int) {
        guard assignments.indices.contains(slot) else { return }
        assignments[slot] = channel
    }

    /// Grows or trims the map to `count` outputs, keeping what is already
    /// patched. New slots are silent rather than guessed: a map that quietly
    /// invents an assignment is one an operator finds out about in a cinema.
    public mutating func resize(toOutputs count: Int) {
        let target = max(1, count)
        if assignments.count > target {
            assignments.removeLast(assignments.count - target)
        } else {
            assignments.append(contentsOf: Array(repeating: nil, count: target - assignments.count))
        }
    }

    /// Assignments that name a channel the source does not have. They come
    /// back as slots, so the UI can point at the rows rather than say
    /// "something is wrong".
    public func slotsReferencingMissingChannels(sourceChannels: Int) -> [Int] {
        assignments.indices.filter { slot in
            guard let source = assignments[slot] else { return false }
            return source < 1 || source > sourceChannels
        }
    }

    /// A channel of the source that no output carries. Not an error — dropping
    /// the HI track is normal — but worth showing, because dropping the centre
    /// is not.
    public func unroutedSourceChannels(sourceChannels: Int) -> [Int] {
        guard sourceChannels > 0 else { return [] }
        let used = Set(assignments.compactMap { $0 })
        return (1...sourceChannels).filter { !used.contains($0) }
    }

    // MARK: Applying it

    /// Interleaves `frameCount` frames of `source` (interleaved,
    /// `sourceChannels` wide) into `destination` (interleaved,
    /// `outputChannelCount` wide) through the map.
    ///
    /// `destination` must hold `frameCount * outputChannelCount` floats. Slots
    /// that are silent, or that name a channel the source has not got, are
    /// written as zero — never left holding whatever the buffer had before,
    /// which on a reused real-time buffer is the previous chunk of somebody
    /// else's audio.
    public func apply(source: UnsafePointer<Float>,
                      sourceChannels: Int,
                      frameCount: Int,
                      into destination: UnsafeMutablePointer<Float>) {
        let outputs = assignments.count
        guard outputs > 0, frameCount > 0, sourceChannels > 0 else { return }
        for slot in 0..<outputs {
            guard let source1 = assignments[slot],
                  source1 >= 1, source1 <= sourceChannels else {
                for frame in 0..<frameCount { destination[frame * outputs + slot] = 0 }
                continue
            }
            let sourceIndex = source1 - 1
            for frame in 0..<frameCount {
                destination[frame * outputs + slot] = source[frame * sourceChannels + sourceIndex]
            }
        }
    }

    // MARK: Hardware

    /// Blackmagic's audio output takes 2, 8 or 16 channels and nothing else, so
    /// a six-channel patch opens the card for eight and lets the last two run
    /// silent. Asking for six fails to enable audio at all — silently, which
    /// is how "the card has no sound" gets blamed on the cable.
    public static func deckLinkChannelCount(forOutputs outputs: Int) -> Int {
        switch outputs {
        case ..<3: return 2
        case 3...8: return 8
        default: return 16
        }
    }

    public var deckLinkChannelCount: Int {
        Self.deckLinkChannelCount(forOutputs: outputChannelCount)
    }

    /// Outputs are NUMBERED, not named.
    ///
    /// Naming them would be the bug this whole type exists to prevent:
    /// calling output 3 "C" is true only of the direct map, and on the swapped
    /// one — the reason anybody opens this screen — output 3 is carrying LFE.
    /// A label that is right until you change the setting it labels is worse
    /// than a number. Sources keep their names, and the UI reads
    /// "Out 3 <- LFE".
    public static func outputLabel(_ slot: Int) -> String {
        String(localized: "Out \(slot + 1)")
    }

    /// What the package calls the channel feeding `slot`, or nil for silence.
    public func sourceLabel(forOutput slot: Int) -> String? {
        guard let source = sourceChannel(forOutput: slot) else { return nil }
        return DCPAudioMonitor.channelLabel(source)
    }
}
