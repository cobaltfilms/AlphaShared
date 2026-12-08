import Foundation
import AlphaSubCore

// MARK: - Routings with names
//
// A room is set up once and used for months, and the same Mac moves between a
// stereo desk, a 5.1 room fed over analogue and a projector fed over HDMI. So
// a routing is something you NAME and come back to, as in easyDCP: built-in
// presets for the arrangements everybody needs, and your own beside them.
//
// The built-in ones are recipes over channel ROLES, not tables of numbers:
// "Stereo downmix" on an 8-output interface fed a 7.1 package is computed for
// that package and that interface, rather than being a 6 × 2 table that knows
// nothing about either. A preset you save is the exact matrix you built.

public struct AudioRoutingPreset: Codable, Equatable, Identifiable, Sendable {

    /// The arrangements that come with the app.
    public enum BuiltIn: String, Codable, CaseIterable, Sendable {
        /// Everything that is programme, folded to outputs 1–2: L/R at unity,
        /// centre and surrounds at −3 dB, LFE left out (ITU-R BS.775).
        case stereoDownmix
        /// L and R alone on 1–2, nothing folded in.
        case frontPair
        /// The centre — the dialogue — on 1 and 2.
        case dialogue
        /// Each output takes the channel of the same role, in ST 429-2 order:
        /// a room wired L R C LFE Ls Rs …
        case discrete
        /// The same with centre and LFE exchanged: HDMI, and most AV
        /// receivers, carry LFE on 3 and centre on 4.
        case discreteHDMI
        /// Source n on output n, whatever it is — 16 channels straight
        /// through, for a recorder or a desk that does its own routing.
        case direct

        public var name: String {
            switch self {
            case .stereoDownmix: return String(localized: "Stereo downmix")
            case .frontPair: return String(localized: "L / R only")
            case .dialogue: return String(localized: "Centre — dialogue")
            case .discrete: return String(localized: "Discrete (L R C LFE Ls Rs …)")
            case .discreteHDMI: return String(localized: "Discrete, HDMI order (LFE on 3, C on 4)")
            case .direct: return String(localized: "Direct — channel n to output n")
            }
        }

        /// The routing this recipe gives for a package laid out as `input` on
        /// a destination with `outputs` channels.
        public func matrix(input: DCPChannelLayout, outputs: Int) -> AudioRoutingMatrix {
            let sources = max(1, input.channelCount)
            var m = AudioRoutingMatrix(outputs: outputs, sources: sources)
            func route(_ role: DCPSoundChannel, to output: Int, dB: Double = 0) {
                guard let channel = input.channel(for: role) else { return }
                m.setGainDB(dB, output: output, source: channel - 1)
            }
            switch self {
            case .stereoDownmix:
                let right = min(1, m.outputs - 1)
                route(.left, to: 0)
                route(.right, to: right)
                for (role, side) in [(DCPSoundChannel.leftSurround, 0), (.leftRearSurround, 0), (.leftCentre, 0),
                                     (.rightSurround, right), (.rightRearSurround, right), (.rightCentre, right)] {
                    route(role, to: side, dB: -3)
                }
                route(.centre, to: 0, dB: -3)
                route(.centre, to: right, dB: -3)
                route(.centreSurround, to: 0, dB: -6)
                route(.centreSurround, to: right, dB: -6)
                // A package with nothing named (mono, or an unknown layout)
                // still has to be heard.
                if m.requiredSourceChannels == 0 {
                    m.setGain(1, output: 0, source: 0)
                    m.setGain(1, output: right, source: min(1, sources - 1))
                }
            case .frontPair:
                route(.left, to: 0)
                route(.right, to: min(1, m.outputs - 1))
            case .dialogue:
                route(.centre, to: 0)
                route(.centre, to: min(1, m.outputs - 1))
            case .discrete, .discreteHDMI:
                let room = Self.roomLayout(outputs: m.outputs)
                for (slot, role) in room.channels.enumerated() where slot < m.outputs {
                    route(role, to: slot)
                }
                if self == .discreteHDMI,
                   let c = room.channels.firstIndex(of: .centre),
                   let lfe = room.channels.firstIndex(of: .lfe) {
                    m.swapOutputs(c, lfe)
                }
            case .direct:
                m = .direct(outputs: outputs, sources: sources)
            }
            return m
        }

        /// The room a destination of this width most likely is: the 5.1 bed,
        /// then the side and rear pairs, then the accessibility pair.
        static func roomLayout(outputs: Int) -> DCPChannelLayout {
            switch outputs {
            case ..<2: return DCPChannelLayout(name: "", channels: [.centre])
            case 2...5: return DCPChannelLayout(name: "", channels: Array(DCPChannelLayout.fiveOne.channels.prefix(max(2, outputs))))
            case 6...7: return .fiveOne
            default: return .sevenOneDSBed
            }
        }
    }

    public var id: UUID
    public var name: String
    /// Set for the presets that come with the app, whose matrix is worked out
    /// for each package and destination; nil for one somebody saved.
    public var builtIn: BuiltIn?
    /// What a saved preset routes. Ignored for a built-in one.
    public var matrix: AudioRoutingMatrix?

    public init(name: String, matrix: AudioRoutingMatrix) {
        self.id = UUID()
        self.name = name
        self.builtIn = nil
        self.matrix = matrix
    }

    public init(builtIn: BuiltIn) {
        // Stable ids, so "which preset is selected" survives a relaunch.
        self.id = UUID(uuidString: Self.builtInIDs[builtIn]!)!
        self.name = builtIn.name
        self.builtIn = builtIn
        self.matrix = nil
    }

    private static let builtInIDs: [BuiltIn: String] = [
        .stereoDownmix: "A1500000-0000-4000-8000-000000000001",
        .frontPair: "A1500000-0000-4000-8000-000000000002",
        .dialogue: "A1500000-0000-4000-8000-000000000003",
        .discrete: "A1500000-0000-4000-8000-000000000004",
        .discreteHDMI: "A1500000-0000-4000-8000-000000000005",
        .direct: "A1500000-0000-4000-8000-000000000006",
    ]

    public static let builtIns: [AudioRoutingPreset] = BuiltIn.allCases.map(AudioRoutingPreset.init(builtIn:))

    /// The routing this preset gives here. A saved one is fitted to the
    /// destination: what does not fit is dropped, and nothing is invented.
    public func matrix(input: DCPChannelLayout, outputs: Int) -> AudioRoutingMatrix {
        if let builtIn { return builtIn.matrix(input: input, outputs: outputs) }
        var fitted = matrix ?? AudioRoutingMatrix(outputs: outputs, sources: max(1, input.channelCount))
        fitted.resize(outputs: outputs, sources: max(fitted.sources, input.channelCount))
        return fitted
    }

    /// Crosspoints of a saved preset that land on outputs this destination
    /// has not got — said before the operator wonders where the surrounds went.
    public func droppedOutputs(onDestinationWith outputs: Int) -> [Int] {
        guard builtIn == nil, let matrix else { return [] }
        return matrix.activeOutputs.filter { $0 >= outputs }.sorted()
    }
}

// MARK: - A file to carry presets between machines

public struct AudioRoutingPresetFile: Codable, Equatable, Sendable {
    public static let fileExtension = "audiorouting"
    public var format = 1
    public var presets: [AudioRoutingPreset]

    public init(presets: [AudioRoutingPreset]) {
        self.presets = presets.filter { $0.builtIn == nil }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Read from somebody else's machine: only saved presets, each with a
    /// matrix, and a fresh id so importing twice never overwrites a preset of
    /// the same id that has since been changed here.
    public static func decode(_ data: Data) throws -> [AudioRoutingPreset] {
        let file = try JSONDecoder().decode(AudioRoutingPresetFile.self, from: data)
        return file.presets.compactMap { preset in
            guard preset.builtIn == nil, let matrix = preset.matrix else { return nil }
            let name = String(preset.name.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
            return AudioRoutingPreset(name: name.isEmpty ? String(localized: "Imported routing") : name,
                                      matrix: matrix)
        }
    }
}
