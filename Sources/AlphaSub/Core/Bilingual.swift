import Foundation

/// A sentence in the interface language and in English at once.
///
/// What a validator says is read in two places: on screen, in the language
/// the app runs in, and in an exported report — a document handed to a lab in
/// another country, which stays in English from its title to its last line.
/// `String(localized:)` gives the first and forgets the second, so a French
/// session exported an English report with French sentences in the middle.
///
/// Written as a literal,
///
///     Bilingual("\(path) renders text but carries no usable font.")
///
/// it resolves the same catalog key `String(localized:)` would — `%@` for each
/// interpolation — and keeps the English it was written in. Only strings
/// interpolate: a number goes in as text, already formatted, so the key is
/// always `%@` and the English reads the same whatever the locale.
public struct Bilingual: ExpressibleByStringInterpolation, Sendable, Equatable {
    /// In the language the app is running in.
    public let localized: String
    /// As written in the source.
    public let english: String

    public init(localized: String, english: String) {
        self.localized = localized
        self.english = english
    }

    public init(stringLiteral value: String) {
        self.init(stringInterpolation: {
            var interpolation = StringInterpolation(literalCapacity: value.count, interpolationCount: 0)
            interpolation.appendLiteral(value)
            return interpolation
        }())
    }

    public init(stringInterpolation: StringInterpolation) {
        english = stringInterpolation.english
        // The app's bundle, as `String(localized:)` resolves: library targets
        // carry no tables of their own, the running app does.
        let format = Bundle.main.localizedString(forKey: stringInterpolation.key,
                                                 value: stringInterpolation.key, table: nil)
        localized = String(format: format, arguments: stringInterpolation.arguments)
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        /// The catalog key: the literal with `%@` where a value goes.
        var key = ""
        var english = ""
        var arguments: [CVarArg] = []

        public init(literalCapacity: Int, interpolationCount: Int) {
            key.reserveCapacity(literalCapacity + interpolationCount * 2)
            english.reserveCapacity(literalCapacity)
        }

        public mutating func appendLiteral(_ literal: String) {
            // A literal percent sign is `%%` in a format string, which is how
            // the catalog keys it as well.
            key += literal.replacingOccurrences(of: "%", with: "%%")
            english += literal
        }

        public mutating func appendInterpolation(_ value: String) {
            key += "%@"
            english += value
            arguments.append(value)
        }
    }

    /// Several sentences as one text, in both languages.
    public static func joined(_ parts: [Bilingual], separator: String = " ") -> Bilingual {
        Bilingual(localized: parts.map(\.localized).joined(separator: separator),
                  english: parts.map(\.english).joined(separator: separator))
    }
}
