import XCTest
@testable import AlphaSubCore

/// Version 1 → 2 migration: `VerticalPosition.percentage` changed from
/// "percent down from the top" to "percent UP from the bottom" (the DCP/SMPTE
/// convention). Projects saved by older builds must open with every cue
/// exactly where it was — cue, per-line block, and track-default percentages
/// are complemented on decode — and must then save as version 2 so a 1.x
/// build refuses them instead of rendering them mirrored.
final class BottomOriginMigrationTests: XCTestCase {

    private func makeLegacyPositionedDocument() -> SubtitleDocument {
        var positionedBlock = TextBlock(plainText: "Top line")
        positionedBlock.verticalPosition = .percentage(86.0)   // legacy: 86 from top
        let sub = Subtitle(
            startTime: .zero,
            endTime: Timecode(totalFrames: 48, frameRate: .fps24),
            textBlocks: [positionedBlock, TextBlock(plainText: "Bottom line")],
            verticalPosition: .percentage(92.0),               // legacy: 92 from top
            useCustomPosition: true
        )
        var track = Track(name: "Legacy", subtitles: [sub])
        track.defaultVerticalPosition = .percentage(92.0)      // legacy: 92 from top
        return SubtitleDocument(tracks: [track])               // version defaults to 1
    }

    /// A version-1 project decodes with every vertical percentage complemented.
    func testVersion1ProjectMigratesToBottomOrigin() throws {
        let legacy = makeLegacyPositionedDocument()
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(SubtitleDocument.self, from: data)

        let track = try XCTUnwrap(decoded.tracks.first)
        let cue = try XCTUnwrap(track.subtitles.first)
        XCTAssertEqual(cue.verticalPosition, .percentage(8.0),
                       "92 from the top must open as 8 from the bottom")
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(14.0),
                       "per-line positions migrate too")
        XCTAssertNil(cue.textBlocks[1].verticalPosition,
                     "a line without its own position must stay nil")
        XCTAssertEqual(track.defaultVerticalPosition, .percentage(8.0),
                       "the track default migrates too")
    }

    /// A version-2 project already uses the bottom-origin convention and must
    /// decode untouched.
    func testVersion2ProjectDecodesUnchanged() throws {
        var doc = makeLegacyPositionedDocument()
        doc.version = 2
        let data = try JSONEncoder().encode(doc)
        let decoded = try JSONDecoder().decode(SubtitleDocument.self, from: data)

        let cue = try XCTUnwrap(decoded.tracks.first?.subtitles.first)
        XCTAssertEqual(cue.verticalPosition, .percentage(92.0))
        XCTAssertEqual(cue.textBlocks[0].verticalPosition, .percentage(86.0))
        XCTAssertEqual(decoded.tracks[0].defaultVerticalPosition, .percentage(92.0))
    }

    /// Explicit vertical percentages are what makes a project unreadable to a
    /// 1.x build (it would render them mirrored), so they — and only they —
    /// raise the required version to 2.
    func testRequiredVersionRisesOnlyWithPercentages() {
        XCTAssertEqual(SubtitleDocument().requiredVersion, 1)

        let plain = SubtitleDocument(tracks: [
            Track(name: "T", subtitles: [
                Subtitle(startTime: .zero, endTime: .zero, textBlocks: [TextBlock(plainText: "Hi")])
            ])
        ])
        XCTAssertEqual(plain.requiredVersion, 1,
                       "safe-area positioning stays version 1")

        XCTAssertEqual(makeLegacyPositionedDocument().requiredVersion, 2,
                       "cue/block/track-default percentages require version 2")

        var defaultOnly = SubtitleDocument(tracks: [Track(name: "T")])
        defaultOnly.tracks[0].defaultVerticalPosition = .percentage(8.0)
        XCTAssertEqual(defaultOnly.requiredVersion, 2,
                       "a track-default percentage alone requires version 2")
    }

    /// The full path a 1.x project takes: open (migrate), save (version
    /// reflects content), reopen (no second migration).
    func testMigratedProjectSavesAsVersion2AndStaysPut() throws {
        let legacy = makeLegacyPositionedDocument()
        let opened = try JSONDecoder().decode(SubtitleDocument.self,
                                              from: JSONEncoder().encode(legacy))
        XCTAssertEqual(opened.tracks[0].subtitles[0].verticalPosition, .percentage(8.0))

        // Save path: ProjectArchive.write pins version to requiredVersion.
        var saved = opened
        saved.version = saved.requiredVersion
        XCTAssertEqual(saved.version, 2)

        let reopened = try JSONDecoder().decode(SubtitleDocument.self,
                                                from: JSONEncoder().encode(saved))
        XCTAssertEqual(reopened.tracks[0].subtitles[0].verticalPosition, .percentage(8.0),
                       "a migrated-then-saved project must not migrate twice")
        XCTAssertEqual(reopened.tracks[0].defaultVerticalPosition, .percentage(8.0))
        XCTAssertTrue(reopened.isOpenableByCurrentBuild)
    }
}
