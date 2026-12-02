import Foundation

// MARK: - What each channel of a sound track file IS
//
// A DCP's sound file is a stack of numbered channels and nothing in the PCM
// says what they mean. ST 429-2 fixes the common cases, MCA labels state them
// when they are present, and the rest of the time the operator knows and the
// file does not.
//
// Two layouts are needed, not one:
//
//   * the INPUT layout says what the package's channels are;
//   * the OUTPUT layout says what the room's outputs are.
//
// The patch between them then falls out of matching roles — the output that
// wants the centre takes whichever input channel IS the centre — instead of
// being a table of numbers the operator has to keep in their head. What roles
// cannot express is a downstream chain that is simply wired differently, which
// is why `DCPOutputChannelMap` stays the low-level truth underneath and can
// always be edited directly.

public enum DCPSoundChannel: String, Codable, Sendable, CaseIterable, Identifiable {
    case left
    case right
    case centre
    case lfe
    case leftSurround
    case rightSurround
    /// 7.1 Dolby Surround: the rear pair, behind Lss/Rss.
    case leftRearSurround
    case rightRearSurround
    /// 6.1: the single rear surround.
    case centreSurround
    /// 7.1 SDDS: the extra front pair, between L/C and C/R.
    case leftCentre
    case rightCentre
    case hearingImpaired
    case visuallyImpairedNarrative
    case motionData
    case syncSignal
    case signLanguage
    /// Present in the container and carrying nothing.
    case unused

    public var id: String { rawValue }

    /// The short name a mixing stage uses.
    public var label: String {
        switch self {
        case .left: return "L"
        case .right: return "R"
        case .centre: return "C"
        case .lfe: return "LFE"
        case .leftSurround: return "Ls"
        case .rightSurround: return "Rs"
        case .leftRearSurround: return "Lrs"
        case .rightRearSurround: return "Rrs"
        case .centreSurround: return "Cs"
        case .leftCentre: return "Lc"
        case .rightCentre: return "Rc"
        case .hearingImpaired: return "HI"
        case .visuallyImpairedNarrative: return "VI-N"
        case .motionData: return "MD"
        case .syncSignal: return "Sync"
        case .signLanguage: return "Sign"
        case .unused: return "—"
        }
    }

    /// Part of the programme a room reproduces, as opposed to an
    /// accessibility, sync or data channel that must never reach a speaker.
    /// This is what stops HI ending up in the surrounds when a wide package
    /// meets a narrow room.
    public var isProgramme: Bool {
        switch self {
        case .left, .right, .centre, .lfe,
             .leftSurround, .rightSurround,
             .leftRearSurround, .rightRearSurround, .centreSurround,
             .leftCentre, .rightCentre:
            return true
        case .hearingImpaired, .visuallyImpairedNarrative,
             .motionData, .syncSignal, .signLanguage, .unused:
            return false
        }
    }
}

public struct DCPChannelLayout: Codable, Sendable, Equatable, Identifiable {

    public var name: String
    /// Channel 1 first. The array's length is the layout's width.
    public var channels: [DCPSoundChannel]

    public var id: String { name }
    public var channelCount: Int { channels.count }

    public init(name: String, channels: [DCPSoundChannel]) {
        self.name = name
        self.channels = channels
    }

    /// The one-based channel carrying `role`, or nil.
    public func channel(for role: DCPSoundChannel) -> Int? {
        guard role != .unused, let index = channels.firstIndex(of: role) else { return nil }
        return index + 1
    }

    public func role(ofChannel oneBased: Int) -> DCPSoundChannel {
        guard oneBased >= 1, oneBased <= channels.count else { return .unused }
        return channels[oneBased - 1]
    }

    // MARK: The layouts that exist
    //
    // ST 429-2's rule, and the one easyDCP's list follows: the bed occupies
    // channels 1..n and the accessibility pair sits immediately after it. A
    // 5.1 bed puts HI/VI-N in 7/8; an eight-channel bed pushes them to 9/10.
    // That is why there is no single "HI is channel 7" constant anywhere here.

    public static let stereo = DCPChannelLayout(
        name: String(localized: "2.0 Stereo"),
        channels: [.left, .right])

    public static let fiveOne = DCPChannelLayout(
        name: String(localized: "5.1"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround])

    public static let fiveOneAccessibility = DCPChannelLayout(
        name: String(localized: "5.1 + HI/VI-N (7/8)"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .hearingImpaired, .visuallyImpairedNarrative])

    public static let sixOne = DCPChannelLayout(
        name: String(localized: "6.1 + HI/VI-N (9/10)"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .centreSurround, .unused,
                   .hearingImpaired, .visuallyImpairedNarrative])

    /// Dolby Surround 7.1 with NO accessibility pair — an eight-channel file.
    ///
    /// This is not a rarity to round off: it is what DaVinci Resolve writes.
    /// A real 7.1 package off a Resolve master is eight channels, and reading
    /// it as the ten-channel layout would look for rear surrounds in 9 and 10
    /// and find nothing there.
    public static let sevenOneDSBed = DCPChannelLayout(
        name: String(localized: "7.1 DS"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .leftRearSurround, .rightRearSurround])

    public static let sevenOneSDDSBed = DCPChannelLayout(
        name: String(localized: "7.1 SDDS"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .leftCentre, .rightCentre])

    /// Dolby Surround 7.1: the 5.1 bed with side surrounds, plus a rear pair.
    public static let sevenOneDS = DCPChannelLayout(
        name: String(localized: "7.1 DS + HI/VI-N (9/10)"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .leftRearSurround, .rightRearSurround,
                   .hearingImpaired, .visuallyImpairedNarrative])

    /// SDDS 7.1: the extra pair is at the FRONT, not the rear.
    public static let sevenOneSDDS = DCPChannelLayout(
        name: String(localized: "7.1 SDDS + HI/VI-N (9/10)"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .leftCentre, .rightCentre,
                   .hearingImpaired, .visuallyImpairedNarrative])

    /// The 16-slot container ISDCF describes, and the one a real package uses.
    ///
    /// The rear surrounds are at 11 and 12, NOT at 9 and 10 — 9 and 10 are the
    /// SDDS front pair, so a 7.1 DS mix and a 7.1 SDDS mix can share one
    /// container without colliding. This was wrong here until it was checked
    /// against the ASC StEM2 SMPTE package, whose CPL states
    ///
    ///     71/L,R,C,LFE,Lss,Rss,-,-,-,-,Lrs,Rrs,-,FSKSync,-,-
    ///
    /// with MCAChannelID 11 for chLrs, 12 for chRrs and 14 for chFSKSync.
    /// Reading that package with the rears at 9/10 would have put the surround
    /// channels on two empty slots and lost the rears entirely.
    public static let isdcfSixteen = DCPChannelLayout(
        name: String(localized: "ISDCF 16 channels"),
        channels: [.left, .right, .centre, .lfe, .leftSurround, .rightSurround,
                   .hearingImpaired, .visuallyImpairedNarrative,
                   .leftCentre, .rightCentre,
                   .leftRearSurround, .rightRearSurround,
                   .motionData, .syncSignal, .signLanguage, .unused])

    /// Every input layout an operator can name.
    public static let inputPresets: [DCPChannelLayout] = [
        .fiveOneAccessibility, .fiveOne, .sixOne,
        .sevenOneDS, .sevenOneDSBed, .sevenOneSDDS, .sevenOneSDDSBed,
        .isdcfSixteen, .stereo,
    ]

    /// Output layouts: what a ROOM is wired for. The accessibility variants
    /// are here too — a QC bay checks the HI track by sending it somewhere.
    public static let outputPresets: [DCPChannelLayout] = [
        .fiveOne, .fiveOneAccessibility, .sixOne,
        .sevenOneDSBed, .sevenOneDS, .sevenOneSDDSBed, .sevenOneSDDS,
        .stereo, .isdcfSixteen,
    ]

    /// The layout a package of `channels` channels most likely is, when
    /// nothing better is known. Deliberately conservative: it names the bed it
    /// is confident about and leaves the rest `unused` rather than inventing a
    /// surround format the file may not be in.
    public static func likely(channelCount: Int) -> DCPChannelLayout {
        switch channelCount {
        case ..<1: return DCPChannelLayout(name: String(localized: "Empty"), channels: [])
        case 1: return DCPChannelLayout(name: String(localized: "Mono"), channels: [.centre])
        case 2: return .stereo
        case 3...6:
            var trimmed = fiveOne
            trimmed.channels = Array(fiveOne.channels.prefix(channelCount))
            trimmed.name = String(localized: "First \(channelCount) of 5.1")
            return trimmed
        case 7:
            var trimmed = fiveOneAccessibility
            trimmed.channels = Array(fiveOneAccessibility.channels.prefix(7))
            return trimmed
        case 8:
            // Eight channels is genuinely ambiguous: a 5.1 bed with HI and
            // VI-N, or a 7.1 bed with none. Both exist and both are ordinary —
            // Resolve writes the second. 5.1+HI/VI-N is the safer guess,
            // because mistaking accessibility for surrounds sends a
            // description track to a speaker, while mistaking surrounds for
            // accessibility only leaves two outputs silent.
            return fiveOneAccessibility
        case 9...10:
            var trimmed = sevenOneDS
            trimmed.channels = Array(sevenOneDS.channels.prefix(channelCount))
            return trimmed
        default:
            var padded = isdcfSixteen
            if channelCount < padded.channels.count {
                padded.channels = Array(padded.channels.prefix(channelCount))
            } else if channelCount > padded.channels.count {
                padded.channels += Array(repeating: .unused,
                                         count: channelCount - padded.channels.count)
            }
            return padded
        }
    }
}

// MARK: - Deriving the patch

extension DCPOutputChannelMap {

    /// The patch that carries each output's role from wherever the input keeps
    /// it. An output whose role the input has not got is left SILENT — an
    /// output silently fed the wrong channel is the fault this whole type
    /// exists to catch, so it is never guessed at.
    public static func matchingRoles(from input: DCPChannelLayout,
                                     to output: DCPChannelLayout) -> DCPOutputChannelMap {
        DCPOutputChannelMap(assignments: output.channels.map { role in
            role == .unused ? nil : input.channel(for: role)
        })
    }

    /// The same, with centre and LFE exchanged at the OUTPUT.
    ///
    /// Not a layout choice: both layouts are right and the chain between them
    /// is wired to a different convention — HDMI's 5.1 carries LFE in slot 3
    /// and centre in slot 4. Expressing it as a layout would mean inventing a
    /// fictitious "HDMI 5.1" whose channel 3 is called LFE, and then every
    /// role match downstream would be reasoning from a lie.
    public func swappingCentreAndLFE(in output: DCPChannelLayout) -> DCPOutputChannelMap {
        guard let centreSlot = output.channels.firstIndex(of: .centre),
              let lfeSlot = output.channels.firstIndex(of: .lfe),
              assignments.indices.contains(centreSlot),
              assignments.indices.contains(lfeSlot) else { return self }
        var swapped = self
        let carried = swapped.assignments[centreSlot]
        swapped.assignments[centreSlot] = swapped.assignments[lfeSlot]
        swapped.assignments[lfeSlot] = carried
        return swapped
    }

    /// Roles the output asks for and the input has not got — the sentence a UI
    /// should show instead of a silent output.
    public static func unmatchedRoles(from input: DCPChannelLayout,
                                      to output: DCPChannelLayout) -> [DCPSoundChannel] {
        output.channels.filter { $0 != .unused && input.channel(for: $0) == nil }
    }

    /// Programme channels the input carries that no output does — the ones
    /// that will not be heard. Dropping HI is normal; dropping Rrs is not.
    public static func droppedProgramme(from input: DCPChannelLayout,
                                        to output: DCPChannelLayout) -> [DCPSoundChannel] {
        input.channels.filter { $0.isProgramme && !output.channels.contains($0) }
    }
}
