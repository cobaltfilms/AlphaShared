import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

// MARK: - Which language names a CPL
//
// The reported failure: a VF whose ISDCF field the operator had set to `IT-EN`
// was written to disk as `IT-XX`. The cause was one field answering two
// questions. `DCPComposition.language` means "the operator picked this in the
// reel editor", and its own documentation says nil means "derive from the
// assigned tracks at export" — but the importer wrote the imported package's
// title code into it. So an `…_IT-XX_…` OV arrived looking like a deliberate
// "no subtitles" choice, which outranked both the English subtitle assigned to
// the CPL and the name the operator had typed.
//
// The derivation lives in one place now because it had been written twice with
// different precedence: the reel editor's tab badge could read "(EN)" while the
// package was written as IT-XX.

final class CompositionLanguageDerivationTests: XCTestCase {

    private func composition(language: String? = nil,
                             titleLanguage: String? = nil,
                             subtitle: DCPAssetRef? = nil) -> DCPComposition {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
        picture.frameRateRaw = "24 1"
        var c = DCPComposition(standard: .smpte, title: "T",
                              reels: [DCPReel(picture: picture, subtitle: subtitle)])
        c.language = language
        c.titleLanguage = titleLanguage
        return c
    }

    private func projectSubtitle(trackID: UUID) -> DCPAssetRef {
        var ref = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                              intrinsicDuration: 240, duration: 240)
        ref.sourceTrackID = trackID
        ref.isAuthored = true
        return ref
    }

    // MARK: The reported bug

    /// An imported OV named `IT-XX` with an English track assigned to it is an
    /// English CPL. Before the fix this answered "XX".
    func testAnAssignedTrackBeatsTheImportedTitle() {
        let track = UUID()
        let c = composition(titleLanguage: "XX", subtitle: projectSubtitle(trackID: track))
        XCTAssertEqual(c.subtitleDCNC { $0 == track ? "en" : nil }, "EN")
    }

    /// The operator's own choice still wins over everything — that is what the
    /// reel editor's picker is for, and a fix that let content override it
    /// would have taken the override away.
    func testAnExplicitChoiceWinsOverTheContent() {
        let track = UUID()
        let c = composition(language: "FR", titleLanguage: "XX",
                            subtitle: projectSubtitle(trackID: track))
        XCTAssertEqual(c.subtitleDCNC { $0 == track ? "en" : nil }, "FR")
    }

    /// Including a deliberate "XX": an operator who says this CPL is
    /// subtitle-free is not overruled by an assignment.
    func testADeliberateXXIsHonoured() {
        let track = UUID()
        let c = composition(language: "XX", subtitle: projectSubtitle(trackID: track))
        XCTAssertEqual(c.subtitleDCNC { $0 == track ? "en" : nil }, "XX")
    }

    // MARK: Falling through

    /// The imported title is still used when there is nothing better — it is a
    /// fallback, not evidence.
    func testTheImportedTitleIsTheFallback() {
        XCTAssertEqual(composition(titleLanguage: "NL").subtitleDCNC { _ in nil }, "NL")
    }

    func testNoSubtitlesAnywhereIsXX() {
        XCTAssertEqual(composition().subtitleDCNC { _ in nil }, "XX")
    }

    /// A subtitle asset with no project track behind it (a referenced or
    /// imported MXF) carries its own tag, and that counts.
    func testAnAssetsOwnLanguageTagCounts() {
        var ref = DCPAssetRef(kind: .subtitle, editRateNum: 24,
                              intrinsicDuration: 240, duration: 240)
        ref.language = "de"
        XCTAssertEqual(composition(titleLanguage: "XX", subtitle: ref)
            .subtitleDCNC { _ in nil }, "DE")
    }

    /// A track whose language is blank must not produce an empty field; fall
    /// through to the next source of truth.
    func testABlankTrackLanguageFallsThrough() {
        let track = UUID()
        let c = composition(titleLanguage: "NL", subtitle: projectSubtitle(trackID: track))
        XCTAssertEqual(c.subtitleDCNC { _ in "" }, "NL")
        XCTAssertEqual(c.subtitleDCNC { _ in nil }, "NL")
    }

    /// BCP-47 is normalized to the DCNC vocabulary, which is what the name uses.
    func testTheTagIsNormalizedToDCNC() {
        let track = UUID()
        let c = composition(subtitle: projectSubtitle(trackID: track))
        XCTAssertEqual(c.subtitleDCNC { $0 == track ? "fr-FR" : nil }, "FR")
        XCTAssertEqual(c.subtitleDCNC { $0 == track ? "pt-BR" : nil }, "QBP")
    }

    // MARK: hasSubtitles

    func testHasSubtitlesTracksTheReels() {
        XCTAssertFalse(composition().hasSubtitles)
        XCTAssertTrue(composition(subtitle: projectSubtitle(trackID: UUID())).hasSubtitles)
    }

    // MARK: Persistence

    /// A project saved before `titleLanguage` existed must still open — the
    /// `isAuthoredFlag` trap: a non-optional property with a default still
    /// throws `keyNotFound`.
    func testLegacyProjectsWithoutTheFieldStillDecode() throws {
        let json = """
        {"uuid":"\(UUID().uuidString)","standard":"smpte","title":"T",
         "contentKind":"feature","issuer":"AlphaSub","editRateNum":24,
         "editRateDen":1,"reels":[],"language":"FR"}
        """
        let c = try JSONDecoder().decode(DCPComposition.self, from: Data(json.utf8))
        XCTAssertEqual(c.language, "FR")
        XCTAssertNil(c.titleLanguage)
    }

    func testTheFieldSurvivesARoundTrip() throws {
        var c = composition(language: "FR", titleLanguage: "XX")
        c.title = "Round"
        let data = try JSONEncoder().encode(c)
        let back = try JSONDecoder().decode(DCPComposition.self, from: data)
        XCTAssertEqual(back.language, "FR")
        XCTAssertEqual(back.titleLanguage, "XX")
    }
}
