import XCTest
@testable import AlphaSubCore

/// A sentence kept in the interface language and in English.
///
/// The test runner's bundle carries no translation, so both sides read the
/// same here; what these pin down is the English side and the key the
/// localized side is looked up under.
final class BilingualTests: XCTestCase {

    func testALiteralKeepsItsEnglish() {
        let sentence: Bilingual = "The document declares no LoadFont."
        XCTAssertEqual(sentence.english, "The document declares no LoadFont.")
        XCTAssertEqual(sentence.localized, sentence.english)
    }

    func testInterpolatedValuesGoIntoBothSides() {
        let path = "sub.mxf", font = "Arial"
        let sentence = Bilingual("\(path) declares the font \(font), which is not in the package.")
        XCTAssertEqual(sentence.english, "sub.mxf declares the font Arial, which is not in the package.")
        XCTAssertEqual(sentence.localized, sentence.english)
    }

    /// The catalog key is the literal with `%@` for each value — the key
    /// `String(localized:)` builds, so one translation serves both.
    func testTheKeyIsThePrintfFormOfTheLiteral() {
        var interpolation = Bilingual.StringInterpolation(literalCapacity: 0, interpolationCount: 0)
        interpolation.appendLiteral("“")
        interpolation.appendInterpolation("Film")
        interpolation.appendLiteral("” reel ")
        interpolation.appendInterpolation("2")
        interpolation.appendLiteral(" is 100% silent.")
        XCTAssertEqual(interpolation.key, "“%@” reel %@ is 100%% silent.")
        XCTAssertEqual(interpolation.english, "“Film” reel 2 is 100% silent.")
        XCTAssertEqual(Bilingual(stringInterpolation: interpolation).localized,
                       "“Film” reel 2 is 100% silent.")
    }

    /// A value is data, not format: a percent sign or a `%@` inside one must
    /// come out as written.
    func testAValueIsNeverReadAsAFormat() {
        let name = "50%_%@_test"
        let sentence = Bilingual("\(name) could not be opened.")
        XCTAssertEqual(sentence.english, "50%_%@_test could not be opened.")
        XCTAssertEqual(sentence.localized, "50%_%@_test could not be opened.")
    }

    func testSentencesJoinOnBothSides() {
        let joined = Bilingual.joined(["One.", "Two."])
        XCTAssertEqual(joined.english, "One. Two.")
        XCTAssertEqual(joined.localized, "One. Two.")
    }
}
