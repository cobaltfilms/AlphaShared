import Foundation
import AlphaSubCore
import AlphaSubDCPNaming
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

// MARK: - Detected Language

/// The result of running language detection over a piece of text.
public struct DetectedLanguage: Equatable, Hashable, Codable {
    public let bcp47: String
    public let script: WritingScript?
    public let confidence: Double

    public init(bcp47: String, script: WritingScript? = nil, confidence: Double) {
        self.bcp47 = bcp47
        self.script = script
        self.confidence = confidence
    }

    public static let undetermined = DetectedLanguage(bcp47: "und", script: nil, confidence: 0)

    public var isUndetermined: Bool { bcp47 == "und" || confidence <= 0.01 }

    /// Display name in the current locale, falling back to the BCP-47 tag.
    public var displayName: String {
        LanguageCodeNormalizer.displayName(bcp47)
    }

    /// Flag emoji (🌐 if no region).
    public var flagEmoji: String {
        LanguageCodeNormalizer.flagEmojiOrGlobe(bcp47)
    }
}

// MARK: - Language Detector

/// Wraps Apple's `NLLanguageRecognizer` to detect the natural language of
/// subtitle text. Returns the top hypothesis with confidence; can also return
/// a ranked list of hypotheses for UI presentation.
public final class LanguageDetector {
    public init() {}

    /// Detect the dominant language of `text`. The optional `hint` biases the
    /// recognizer towards a particular language (e.g. the track's previously
    /// detected language).
    public func detect(_ text: String, hint: String? = nil) -> DetectedLanguage {
        detectHypotheses(text, max: 1, hint: hint).first ?? .undetermined
    }

    /// Return up to `max` ranked hypotheses, highest confidence first.
    public func detectHypotheses(_ text: String, max: Int = 3, hint: String? = nil) -> [DetectedLanguage] {
        let trimmed = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [.undetermined] }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        if let hint, !hint.isEmpty {
            recognizer.languageHints = [NLLanguage(hint): 1.0]
        }
        recognizer.processString(trimmed)
        let hypotheses = recognizer.languageHypotheses(withMaximum: max)
        return hypotheses.compactMap { lang, confidence in
            let tag = lang.rawValue
            guard !tag.isEmpty, tag != "und" else { return .undetermined }
            return DetectedLanguage(
                bcp47: LanguageCodeNormalizer.normalize(tag) ?? tag,
                script: WritingScript.detect(in: trimmed),
                confidence: Double(confidence)
            )
        }
        #else
        return [.undetermined]
        #endif
    }

    /// Detect the dominant writing script of `text`.
    public func detectScript(_ text: String) -> WritingScript {
        WritingScript.detect(in: text)
    }

    /// Sample `sample` cues from `subtitles` and detect the dominant language
    /// of the concatenated text. Returns nil if the track has no text.
    public func detectTrackLanguage(in subtitles: [Subtitle], sample: Int = 50) -> DetectedLanguage? {
        let candidates = subtitles.prefix(sample).map { $0.plainText }
        let joined = candidates.joined(separator: " ")
        guard !joined.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty else { return nil }
        let detected = detect(joined)
        return detected.isUndetermined ? nil : detected
    }
}
