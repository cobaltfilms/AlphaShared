import Foundation

// MARK: - MainSoundConfiguration, both directions
//
// The ST 429-16 element is "<group>/<slot>,<slot>,…": a soundfield group
// symbol, then one entry per channel of the sound track file, with "-" for a
// slot the mix does not use. "51/L,R,C,LFE,Ls,Rs" is a 5.1 mix in a 6-channel
// container; "51/L,R,C,LFE,Ls,Rs,-,-,-,-,-,-,-,-,-,-" is the same mix in the
// 16-slot RDD 52 Table 3 container.
//
// It lives here, in the read layer, because both sides need it and they are
// not allowed to depend on each other: the writer states it, and the validator
// checks that statement against the essence. When those two derived it
// separately, a package shipped claiming 5.1 over an eight-channel 7.1 mix —
// the CPL said one thing, the MXF held another, and nothing compared them.

public enum DCPSoundConfiguration {

    /// The channel slots each soundfield group names, in channel order, keyed
    /// by the group prefix that opens the configuration string.
    ///
    /// Mono is "10" and stereo "20" by convention — ST 428-12 has no tag
    /// symbol for either (see research/08-dcp-mca-audio.md §2.2).
    public static let canonicalSlots: [String: [String]] = [
        "10":  ["C"],
        "20":  ["L", "R"],
        "51":  ["L", "R", "C", "LFE", "Ls", "Rs"],
        "61":  ["L", "R", "C", "LFE", "Ls", "Rs", "Cs"],
        "71":  ["L", "R", "C", "LFE", "Lss", "Rss", "Lrs", "Rrs"],
        "SDS": ["L", "R", "C", "LFE", "Ls", "Rs", "Lc", "Rc"],
    ]

    /// Every ST 428-12 tag symbol a slot may name: the soundfield-group
    /// channels above, plus the RDD 52 §10.3.1 optional channels.
    public static let channelSymbols: Set<String> =
        Set(canonicalSlots.values.flatMap { $0 })
            .union(["HI", "VIN", "DBOX", "FSKSync", "SLVS"])

    /// The configuration string for a channel count, or nil for a count with
    /// no conventional layout.
    ///
    /// Eight channels are written as 7.1 DS (side + rear surrounds), which is
    /// what "71" means in an ISDCF name and what a mix stage delivers. A 7.1
    /// SDDS mix — left-centre/right-centre instead of rear surrounds — is also
    /// eight channels and cannot be told apart from the essence, so a caller
    /// that knows it has SDDS states it rather than deriving it.
    public static func string(channels: Int) -> String? {
        let group: String
        switch channels {
        case 1: group = "10"
        case 2: group = "20"
        case 6: group = "51"
        case 7: group = "61"
        case 8: group = "71"
        default: return nil
        }
        guard let slots = canonicalSlots[group] else { return nil }
        return group + "/" + slots.joined(separator: ",")
    }

    /// How many channels a configuration string describes — the slots after
    /// the "/", not counting the "-" padding of a wider container.
    public static func channelCount(_ config: String?) -> Int? {
        guard let config, let slash = config.firstIndex(of: "/") else { return nil }
        let slots = config[config.index(after: slash)...]
            .split(separator: ",", omittingEmptySubsequences: false)
            .filter { $0.trimmingCharacters(in: .whitespaces) != "-" }
        return slots.isEmpty ? nil : slots.count
    }

    /// Pad a configuration out to a container's slot count, per RDD 52's
    /// fixed 16-slot map. Already-wide-enough strings are returned unchanged.
    public static func padded(_ config: String, toChannels width: Int) -> String {
        let parts = config.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return config }
        var slots = parts[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard slots.count < width else { return config }
        slots.append(contentsOf: Array(repeating: "-", count: width - slots.count))
        return "\(parts[0])/\(slots.joined(separator: ","))"
    }

    // MARK: - Malformed channel symbols

    /// One slot naming something that is not an ST 428-12 tag symbol.
    public struct Defect: Sendable, Equatable {
        /// 1-based position of the slot within the configuration string.
        public let slot: Int
        /// What the CPL actually wrote.
        public let stated: String
        /// The symbol the slot should carry, when the group's canonical
        /// layout makes that unambiguous — nil when we can only report it.
        public let corrected: String?

        public init(slot: Int, stated: String, corrected: String?) {
            self.slot = slot
            self.stated = stated
            self.corrected = corrected
        }
    }

    /// A configuration string that names channels no symbol register defines,
    /// with the repair when one is derivable.
    public struct Repair: Sendable, Equatable {
        public let original: String
        /// Only safe to write back when `isComplete`. Otherwise it carries
        /// whatever slots *could* be resolved and still holds the ones that
        /// could not — a string that is neither the package's claim nor a
        /// conformant layout, and must not be stored as either.
        public let corrected: String
        public let defects: [Defect]

        /// Whether every defect had a derivable symbol. A partial repair still
        /// leaves the string non-conformant and must not be reported as fixed.
        public var isComplete: Bool { defects.allSatisfy { $0.corrected != nil } }

        /// The malformed symbols, in slot order — for telling the operator
        /// exactly what was wrong without dumping the whole string twice.
        public var statedSymbols: [String] { defects.map(\.stated) }
    }

    /// Checks each slot against the tag-symbol register and repairs what it
    /// can. Returns nil when the string is well-formed — the common case, so
    /// callers can treat non-nil as "something to say".
    ///
    /// The repair is deliberately narrow: a slot is a defect only when it
    /// names nothing in the register at all. A slot naming a *valid* symbol
    /// that is merely unusual for its group (7.1 side surrounds written into
    /// an SDDS layout, say) is left alone — the register cannot tell an error
    /// from a deliberate choice there, and guessing would rewrite correct
    /// packages.
    ///
    /// What this does catch, because it is unambiguous: a DaVinci Resolve DCP
    /// export (through 20) writes a 5.1 layout as `51/L,R,C,LFE,LsLss,RsRss`
    /// — each surround slot carrying its own symbol concatenated with the 7.1
    /// symbol for the same speaker position. `Ls` is a prefix of `LsLss`, so
    /// the intended channel is not in doubt.
    ///
    /// The CPL's `Creator` does not identify these: the reference specimen
    /// (a delivered feature) says `easyDCP Creator+ 4.3.4`, while other
    /// packages from that same creator version are clean. Detect on the
    /// string, never on the tool that claims to have written it.
    public static func repair(_ config: String?) -> Repair? {
        guard let config, !config.isEmpty else { return nil }
        let parts = config.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        // No "/" at all is a different defect — a grammar violation rather
        // than a bad symbol — and belongs to whatever checks the grammar.
        guard parts.count == 2 else { return nil }
        let group = String(parts[0])
        let canonical = canonicalSlots[group] ?? []

        var slots = parts[1]
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var defects: [Defect] = []

        for (index, slot) in slots.enumerated() {
            // "-" is an unused container slot, not a channel.
            guard slot != "-", !channelSymbols.contains(slot) else { continue }
            let expected = index < canonical.count ? canonical[index] : nil
            let corrected = expected.flatMap {
                slot.lowercased().hasPrefix($0.lowercased()) ? $0 : nil
            }
            defects.append(Defect(slot: index + 1, stated: slot, corrected: corrected))
            if let corrected { slots[index] = corrected }
        }

        guard !defects.isEmpty else { return nil }
        return Repair(original: config,
                      corrected: group + "/" + slots.joined(separator: ","),
                      defects: defects)
    }
}

/// The SMPTE ST 429-2 Annex A channel assignment a sound track file declares.
///
/// A DCP sound track file must declare one of these. "Not labeled" is not a
/// value a DCP may carry — easyDCP rejects such a file outright with "Audio
/// Channel Format (Not Labeled) not supported by specification".
///
/// Configuration 4 is the odd one: it pins no layout and means "the channels
/// are described by ST 377-4 MCA labels". RDD 52 §10.3.1 requires it for
/// Bv2.1, and it is only honest alongside the labels themselves.
public enum DCPChannelAssignmentConfig: Int, Codable, Sendable, CaseIterable {
    case fiveOne = 1          // Configuration 1 — 5.1 with optional HI/VI
    case sixOne = 2           // Configuration 2 — 6.1
    case sevenOneSDDS = 3     // Configuration 3 — 7.1 SDDS
    case wildTrack = 4        // Configuration 4 — described by MCA labels
    case sevenOneDS = 5       // Configuration 5 — 7.1 DS
    case mca = 6              // Configuration 6 — ST 377-4 MCA labels

    /// What a bare channel count implies, when nothing better is known.
    ///
    /// Counts with no plain-429-2 configuration of their own (1, 2, and the
    /// 16-slot Bv2.1 container) return nil and are labelled through MCA.
    public static func forChannelCount(_ channels: Int) -> DCPChannelAssignmentConfig? {
        switch channels {
        case 6: return .fiveOne
        case 7: return .sixOne
        case 8: return .sevenOneDS
        default: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .fiveOne:      return "5.1"
        case .sixOne:       return "6.1"
        case .sevenOneSDDS: return "7.1 SDDS"
        case .wildTrack:    return String(localized: "Wild Track (MCA labels)")
        case .sevenOneDS:   return "7.1 DS"
        case .mca:          return String(localized: "MCA labels")
        }
    }
}
