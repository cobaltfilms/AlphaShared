import Foundation
import AlphaSubCore

// MARK: - Delivering a KDM to the booth
//
// A KDM is self-contained. It carries the signer's whole certificate chain
// inside its own Signature element (SMPTE ST 430-1 §8), and ST 430-1 §5.1 says
// the format was designed so a recipient needs no store of root certificates at
// all. ISDCF Doc 5 Annex A makes it explicit: the "Trusted Root" rule is N/A
// for the KDM signing chain — a media block anchors only the *recipient* chain,
// which is its own device certificate. So there is nothing to install, nothing
// to trust, and nothing to send but the keys.
//
// This builds the covering email that goes with them: what the film is, which
// server the keys are for, and when they open and close. Nothing more.
//
// Everything here is pure text: no file system, no mail client, no UI. The
// language is the RECIPIENT's, chosen per delivery, which is why none of it
// goes through `String(localized:)` — that would follow the operator's own
// interface language and send a Portuguese cinema a Dutch email.

public enum KDMDelivery {

    // MARK: Language

    /// The languages a covering email can be written in. The six AlphaDCP
    /// itself speaks, plus English, which is what a lab in a seventh country
    /// will expect.
    public enum Language: String, CaseIterable, Sendable, Codable, Identifiable {
        case en, fr, de, es, it, nl, pt

        public var id: String { rawValue }

        /// The language's own name for itself — what a picker of recipient
        /// languages should show, since the person choosing is picking on
        /// behalf of someone else.
        public var endonym: String {
            switch self {
            case .en: return "English"
            case .fr: return "Français"
            case .de: return "Deutsch"
            case .es: return "Español"
            case .it: return "Italiano"
            case .nl: return "Nederlands"
            case .pt: return "Português"
            }
        }

        /// The best match for an interface language code, falling back to
        /// English rather than to the operator's own tongue.
        public static func matching(_ identifier: String) -> Language {
            let base = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? identifier
            return Language(rawValue: base.lowercased()) ?? .en
        }
    }

    // MARK: The facts of one delivery

    public struct Context: Sendable {
        /// The film, as the CPL names it.
        public var contentTitle: String
        /// The screen or cinema, as the cinema itself named the certificate
        /// folder. This is the only name the recipient will recognise.
        public var screenLabel: String
        /// The KDM files attached, in the order they were written.
        public var kdmFilenames: [String]
        /// The compositions those KDMs unlock.
        public var compositionIDs: [String]
        public var notBefore: Date
        public var notAfter: Date
        public var language: Language
        /// Signed off with, when the operator gave a name.
        public var senderName: String?

        public init(contentTitle: String,
                    screenLabel: String,
                    kdmFilenames: [String],
                    compositionIDs: [String] = [],
                    notBefore: Date,
                    notAfter: Date,
                    language: Language,
                    senderName: String? = nil) {
            self.contentTitle = contentTitle
            self.screenLabel = screenLabel
            self.kdmFilenames = kdmFilenames
            self.compositionIDs = compositionIDs
            self.notBefore = notBefore
            self.notAfter = notAfter
            self.language = language
            self.senderName = senderName
        }
    }

    public struct Draft: Sendable, Equatable {
        public var subject: String
        public var body: String
    }

    // MARK: Dates
    //
    // Deliberately not locale-formatted. A validity window is the one thing in
    // a KDM email that must not be misread, and "09/12/2026" means two
    // different days either side of the Atlantic. ISO order plus the explicit
    // offset says one thing everywhere — and the offset matters on its own: a
    // window that opens at the issuer's midnight opens at the booth's evening.

    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date) + " (UTC" + offset(timeZone, at: date) + ")"
    }

    private static func offset(_ zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let sign = seconds < 0 ? "-" : "+"
        let total = abs(seconds) / 60
        return String(format: "%@%02d:%02d", sign, total / 60, total % 60)
    }

    // MARK: The covering email

    public static func draft(_ context: Context) -> Draft {
        let s = strings(for: context.language)

        var lines: [String] = []
        lines.append(s.greeting)
        lines.append("")
        lines.append(s.intro(context.contentTitle))
        lines.append("")

        // The facts, as a block a projectionist can copy into their own log.
        let fileLabel = context.kdmFilenames.count == 1 ? s.kdmFile : s.kdmFiles
        lines.append(fileLabel + s.colon + context.kdmFilenames.joined(separator: ", "))
        if !context.compositionIDs.isEmpty {
            lines.append(s.composition + s.colon + context.compositionIDs.joined(separator: ", "))
        }
        lines.append(s.validity + s.colon + timestamp(context.notBefore) + " → " + timestamp(context.notAfter))
        lines.append(s.targetServer + s.colon + context.screenLabel)
        lines.append("")

        // Two steps, numbered because a booth reads this standing up.
        lines.append(s.procedureHeading)
        lines.append("1. " + s.stepIngest)
        lines.append("2. " + s.stepCheckCPL)
        lines.append("")

        lines.append(s.confirm)
        lines.append("")
        lines.append(s.signoff)
        if let name = context.senderName, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append(name)
        }

        return Draft(subject: s.subject(context.contentTitle, context.screenLabel),
                     body: lines.joined(separator: "\n"))
    }
}
