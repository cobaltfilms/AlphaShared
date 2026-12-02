import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

// MARK: - Whose position wins on a DCP export
//
// The V position in the export dialog looked broken, and was: a cue carrying a
// position of its own ignored it, and the DCP Subtitle Settings sheet writes
// the TRACK default as an explicit percentage — so once that sheet had been
// opened, the dialog's number had no effect on anything, with nothing on screen
// to say so. Both readings are legitimate; the export just has to be told which
// one it means.

final class DCPPositionSourceTests: XCTestCase {

    private func track(customPosition: Bool) -> Track {
        var sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(segments: [TextSegment(text: "Une ligne")])])
        sub.useCustomPosition = customPosition
        sub.verticalPosition = VerticalPosition.percentage(42.0)
        var t = Track(name: "FR", language: "fr", subtitles: [sub], frameRate: .fps24)
        t.defaultVerticalPosition = VerticalPosition.percentage(31.0)
        return t
    }

    private func options(_ source: DCPPositionSource?) -> ExportOptions {
        var o = ExportOptions()
        o.vPosition = 12.0            // what the dialog is asking for
        o.lineHeight = 7.0
        if let source { o.extra[DCPPositionSource.optionKey] = source.rawValue }
        return o
    }

    /// SMPTE ST 428-7 spells it `Vposition`; InterOp CineCanvas spells it
    /// `VPosition`. Same number, different standard.
    private func vpositions(_ xml: String, attribute: String = "Vposition") -> [String] {
        var out: [String] = []
        var rest = Substring(xml)
        while let r = rest.range(of: attribute + "=\"") {
            rest = rest[r.upperBound...]
            if let end = rest.firstIndex(of: "\"") { out.append(String(rest[..<end])) }
        }
        return out
    }

    // MARK: SMPTE

    /// The default has to stay what every existing export already does, or an
    /// old project silently re-lays-out the next time it is written.
    func testAuthoredIsTheDefaultAndKeepsTheCuesOwnPosition() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track(customPosition: true)],
                                                             options: options(nil)),
                         as: UTF8.self)
        XCTAssertEqual(vpositions(xml), ["42.0"])
    }

    func testAuthoredFallsBackToTheTrackDefaultWhenTheCueHasNoPosition() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track(customPosition: false)],
                                                             options: options(.authored)),
                         as: UTF8.self)
        XCTAssertEqual(vpositions(xml), ["31.0"],
                       "the track default, which the settings sheet writes as a percentage")
    }

    /// The point of the whole exercise: the dialog's number reaches the file.
    func testSettingsReplacesACuesOwnPosition() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track(customPosition: true)],
                                                             options: options(.settings)),
                         as: UTF8.self)
        XCTAssertEqual(vpositions(xml), ["12.0"])
    }

    func testSettingsAlsoOverridesTheTrackDefault() throws {
        let xml = String(decoding: try DCPSMPTEExporter.export([track(customPosition: false)],
                                                             options: options(.settings)),
                         as: UTF8.self)
        XCTAssertEqual(vpositions(xml), ["12.0"])
    }

    /// Overriding must not flatten a two-line cue onto one baseline: the lines
    /// still stack by the line height above the position asked for.
    func testAnOverriddenTwoLineCueStillStacks() throws {
        var sub = Subtitle(
            startTime: Timecode(h: 0, m: 0, s: 1, f: 0, frameRate: .fps24),
            endTime: Timecode(h: 0, m: 0, s: 3, f: 0, frameRate: .fps24),
            textBlocks: [TextBlock(segments: [TextSegment(text: "Première")]),
                         TextBlock(segments: [TextSegment(text: "Seconde")])])
        sub.useCustomPosition = true
        sub.verticalPosition = VerticalPosition.percentage(42.0)
        var t = Track(name: "FR", language: "fr", subtitles: [sub], frameRate: .fps24)
        t.defaultVerticalPosition = VerticalPosition.percentage(31.0)

        let xml = String(decoding: try DCPSMPTEExporter.export([t], options: options(.settings)),
                         as: UTF8.self)
        XCTAssertEqual(vpositions(xml), ["19.0", "12.0"],
                       "top line one line height above the baseline")
    }

    // MARK: InterOp — the same file, written to the other standard

    func testInterOpHonoursTheSameChoice() throws {
        let authored = String(decoding: try DCPInterOpExporter.export([track(customPosition: true)],
                                                                    options: options(.authored)),
                              as: UTF8.self)
        XCTAssertEqual(vpositions(authored, attribute: "VPosition"), ["42.0"])

        let overridden = String(decoding: try DCPInterOpExporter.export([track(customPosition: true)],
                                                                      options: options(.settings)),
                                as: UTF8.self)
        XCTAssertEqual(vpositions(overridden, attribute: "VPosition"), ["12.0"])
    }

    // MARK: The option itself

    func testAnAbsentOrUnknownChoiceReadsAsAuthored() {
        XCTAssertEqual(DCPPositionSource(nil), .authored)
        XCTAssertEqual(DCPPositionSource(ExportOptions()), .authored)
        var o = ExportOptions()
        o.extra[DCPPositionSource.optionKey] = "nonsense"
        XCTAssertEqual(DCPPositionSource(o), .authored)
    }
}
