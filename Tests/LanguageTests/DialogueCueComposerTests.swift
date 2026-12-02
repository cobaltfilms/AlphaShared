import XCTest
@testable import AlphaSubLanguage

final class DialogueCueComposerTests: XCTestCase {

    /// A title's full stop does not end a sentence; an ordinary one does.
    func testSentencesAreNotSplitAfterATitle() {
        XCTAssertEqual(DialogueCueComposer.splitSentences("Bonjour M. Dupont. Ça va ?"),
                       ["Bonjour M. Dupont.", "Ça va ?"])
        XCTAssertEqual(DialogueCueComposer.splitSentences("I saw Dr. Smith. He was fine."),
                       ["I saw Dr. Smith.", "He was fine."])
        XCTAssertEqual(DialogueCueComposer.splitSentences("Il mesure 300 m. Dupont le sait."),
                       ["Il mesure 300 m.", "Dupont le sait."])
        let timed = DialogueCueComposer.timedSentences(
            fromSegments: [("Bonjour M. Dupont.", 0, 2), ("Ça va ?", 3, 4)])
        XCTAssertEqual(timed.map(\.text), ["Bonjour M. Dupont.", "Ça va ?"])
    }

    /// Both lines must fit with the dash that leads them.
    func testPairingCountsTheDash() {
        let question = String(repeating: "a", count: 39) + "?"          // 40
        XCTAssertTrue(DialogueCueComposer.shouldPair(question: question, answer: "Yes.", maxCPL: 42))
        XCTAssertFalse(DialogueCueComposer.shouldPair(question: "a" + question, answer: "Yes.", maxCPL: 42))
        XCTAssertFalse(DialogueCueComposer.shouldPair(question: "Why?", answer: "a" + question, maxCPL: 42))
    }

    /// A sentence takes the speaker of the segment it starts in, and the
    /// same known speaker twice is not an exchange.
    func testTheSameSpeakerIsNotPairedWithThemself() {
        let same = DialogueCueComposer.timedSentences(fromSpeakerSegments: [
            ("Any ideas?", 0, 1, "A"), ("I have none.", 1.2, 2, "A")])
        XCTAssertEqual(same.map(\.speaker), ["A", "A"])
        XCTAssertFalse(DialogueCueComposer.compose(sentences: same, maxCPL: 42, maxLines: 2, language: "en")
            .contains { $0.isDialogue })

        let unknown = DialogueCueComposer.timedSentences(fromSegments: [("Any ideas?", 0, 1), ("None.", 1.2, 2)])
        XCTAssertTrue(DialogueCueComposer.compose(sentences: unknown, maxCPL: 42, maxLines: 2, language: "en")
            .contains { $0.isDialogue })
    }

    /// Punctuation typed with a space before it never opens a chunk.
    func testChunksKeepSpacedPunctuationWithItsWord() {
        let text = "Est-ce que tu peux vraiment venir me chercher à la gare demain matin ?"
        for cpl in 12...40 {
            let chunks = DialogueCueComposer.chunksFittingCueBudget(text, maxCPL: cpl, maxLines: 1, language: "fr")
            XCTAssertFalse(chunks.contains("?"), "cpl \(cpl): \(chunks)")
            XCTAssertEqual(chunks.joined(separator: " "), text)
        }
    }
}
