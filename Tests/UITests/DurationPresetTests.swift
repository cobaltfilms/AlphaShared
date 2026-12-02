import XCTest
import SwiftUI
import AlphaSubCore
@testable import AlphaSubUI

final class DurationPresetTests: XCTestCase {

    // MARK: - parseDurationSeconds

    private func parsed(_ s: String) -> Double? { parseDurationSeconds(s) }

    private func assertParses(_ s: String, _ expected: Double, file: StaticString = #filePath, line: UInt = #line) {
        guard let v = parseDurationSeconds(s) else {
            XCTFail("Expected \"\(s)\" to parse but got nil", file: file, line: line)
            return
        }
        XCTAssertEqual(v, expected, accuracy: 1e-9, file: file, line: line)
    }

    func testParsesDecimalSeconds() {
        assertParses("0.833", 0.833)
        assertParses("7", 7.0)
        assertParses("7.5", 7.5)
        assertParses("0", 0.0)
    }

    func testParsesCommaDecimalSeparator() {
        assertParses("0,833", 0.833)
        assertParses("7,25", 7.25)
    }

    func testParsesTrailingSSuffix() {
        // Formatter outputs "%.2fs" → "0.83s". Clicking away without
        // editing must round-trip the formatted value back to seconds.
        assertParses("0.83s", 0.83)
        assertParses("7.00s", 7.0)
        assertParses("12s", 12.0)
        assertParses("0.833 sec", 0.833)
        assertParses("7 secs", 7.0)
        assertParses("5 seconds", 5.0)
        assertParses("  0.83s  ", 0.83)   // trimmed
    }

    func testParsesMinutesSeconds() {
        assertParses("0:30", 30.0)
        assertParses("1:30", 90.0)
        assertParses("1:30.5", 90.5)
        assertParses("0:00.833", 0.833)
    }

    func testParsesHoursMinutesSeconds() {
        assertParses("0:00:07", 7.0)
        assertParses("1:02:03", 3723.0)
        assertParses("1:02:03.5", 3723.5)
    }

    func testTrimsWhitespace() {
        assertParses("  0.833  ", 0.833)
        assertParses("  1:30  ", 90.0)
    }

    func testRejectsInvalidInput() {
        XCTAssertNil(parseDurationSeconds(""))
        XCTAssertNil(parseDurationSeconds("   "))
        XCTAssertNil(parseDurationSeconds("abc"))
        XCTAssertNil(parseDurationSeconds("1:2:3:4"))
        XCTAssertNil(parseDurationSeconds(":30"))
        XCTAssertNil(parseDurationSeconds("1:"))
        XCTAssertNil(parseDurationSeconds("-1"))
        XCTAssertNil(parseDurationSeconds("1:-30"))
    }

    // MARK: - DurationPreset.apply

    func testApplyDCPSMPTEPresetMirrorsCinemaNorms() {
        var s = SubtitleDisplaySettings()
        s.minDurationSeconds = 5
        s.maxDurationSeconds = 99
        s.cplLimit = 99
        s.cpsLimit = 99
        s.gapFrames = 99

        // DCP SMPTE preset carries the cinema norms (52 CPL, 15-frame min,
        // 2-frame gap); its nil fields (max duration, CPS) reset to Generic.
        DurationPreset.bundled.first { $0.id == "dcp_smpte" }!.apply(to: &s)
        XCTAssertEqual(s.minDurationSeconds, 15.0 / 24.0, accuracy: 1e-9)
        XCTAssertEqual(s.maxDurationSeconds, 12.0, accuracy: 1e-9)   // nil → generic
        XCTAssertEqual(s.cplLimit, 52)
        XCTAssertEqual(s.cpsLimit, 20.0, accuracy: 1e-9)             // nil → generic
        XCTAssertEqual(s.gapFrames, 2)
    }

    func testApplyDCPInterOpPresetMirrorsCinemaNorms() {
        var s = SubtitleDisplaySettings()
        DurationPreset.bundled.first { $0.id == "dcp_interop" }!.apply(to: &s)
        XCTAssertEqual(s.cplLimit, 52)
        XCTAssertEqual(s.minDurationSeconds, 15.0 / 24.0, accuracy: 1e-9)
        XCTAssertEqual(s.gapFrames, 2)
    }

    func testApplyNetflixPreset() {
        var s = SubtitleDisplaySettings()
        DurationPreset.bundled.first { $0.id == "netflix" }!.apply(to: &s)
        XCTAssertEqual(s.minDurationSeconds, 5.0 / 6.0, accuracy: 1e-9)
        XCTAssertEqual(s.maxDurationSeconds, 7.0, accuracy: 1e-9)
        XCTAssertEqual(s.cplLimit, 42)
        XCTAssertEqual(s.cpsLimit, 20.0, accuracy: 1e-9)
        XCTAssertEqual(s.gapFrames, 2)
        XCTAssertEqual(s.presetID, "netflix")
        // The linter ignores displaySettings.minDurationSeconds when this
        // is true — it falls back to the per-language SubtitleProfile
        // defaults. Applying a preset must opt into the manual values.
        XCTAssertFalse(s.useProfileDefaults, "preset must set useProfileDefaults=false so the linter honors it")
    }

    func testApplyITunesPresetFallsBackToGenericForNilFields() {
        var s = SubtitleDisplaySettings()
        DurationPreset.bundled.first { $0.id == "itunes" }!.apply(to: &s)
        // iTunes defines only max=8 and cpl=42; the rest come from Generic.
        XCTAssertEqual(s.minDurationSeconds, 1.0, accuracy: 1e-9)   // generic
        XCTAssertEqual(s.maxDurationSeconds, 8.0, accuracy: 1e-9)   // iTunes
        XCTAssertEqual(s.cplLimit, 42)                                // iTunes
        XCTAssertEqual(s.cpsLimit, 20.0, accuracy: 1e-9)            // generic
        XCTAssertEqual(s.gapFrames, 4)                               // generic
        XCTAssertEqual(s.presetID, "itunes")
    }

    func testApplyKeepsMaxAtLeastMinPlusHalfSecond() {
        // A hypothetical preset with min > max should still produce a sane state.
        let weird = DurationPreset(id: "weird", displayName: "Weird", category: .generic,
                                   minDurationSeconds: 10, maxDurationSeconds: 5,
                                   cplLimit: nil, cpsLimit: nil, gapFrames: nil)
        var s = SubtitleDisplaySettings()
        weird.apply(to: &s)
        XCTAssertEqual(s.maxDurationSeconds, 10.5, accuracy: 1e-9)
    }

    // MARK: - DurationPreset.current(for:)

    func testCurrentReturnsMatchingPreset() {
        var s = SubtitleDisplaySettings()
        DurationPreset.bundled.first { $0.id == "netflix" }!.apply(to: &s)
        let cur = DurationPreset.current(for: s)
        XCTAssertEqual(cur.id, "netflix")
    }

    func testCurrentReturnsGenericForDefaultSettings() {
        let s = SubtitleDisplaySettings()
        let cur = DurationPreset.current(for: s)
        XCTAssertEqual(cur.id, "generic")
    }

    func testCurrentReturnsCustomWhenPresetIDIsCustom() {
        var s = SubtitleDisplaySettings()
        s.presetID = "custom"
        let cur = DurationPreset.current(for: s)
        XCTAssertEqual(cur.id, "custom")
    }

    /// Regression: presets whose values coincide with Generic defaults
    /// (Amazon, WebVTT, TTML, DCP SMPTE, DCP InterOp) must still be
    /// identifiable after being applied, so the settings-bar menu shows
    /// the right name. Before storing `presetID` on settings, the bar
    /// showed "Generic" for all of these.
    func testCurrentStaysOnPresetsWithGenericCoincidentValues() {
        for presetID in ["amazon", "webvtt", "ttml", "dcp_smpte", "dcp_interop"] {
            var s = SubtitleDisplaySettings()
            DurationPreset.bundled.first { $0.id == presetID }!.apply(to: &s)
            let cur = DurationPreset.current(for: s)
            XCTAssertEqual(cur.id, presetID, "preset \(presetID) should stay selected after apply")
        }
    }

    func testLegacySettingsWithNilPresetIDDefaultToGeneric() {
        // Simulate a pre-update UserDefaults blob: presetID key absent.
        var s = SubtitleDisplaySettings()
        s.presetID = nil
        let cur = DurationPreset.current(for: s)
        XCTAssertEqual(cur.id, "generic")
    }

    // MARK: - UserPresetStore

    /// Use a fresh UserDefaults instance so tests don't pollute or read
    /// the real user's saved presets.
    private func makeStore() -> UserPresetStore {
        let suite = UserDefaults(suiteName: "alphasub.tests.\(UUID().uuidString)")!
        return UserPresetStore(defaults: suite)
    }

    func testUserPresetSaveAndLoad() {
        let store = makeStore()
        var s = SubtitleDisplaySettings()
        s.minDurationSeconds = 0.5
        s.maxDurationSeconds = 9.0
        s.cplLimit = 39
        s.cpsLimit = 18.0
        s.gapFrames = 3

        let saved = store.save(name: "My Netflix", from: s)
        XCTAssertEqual(saved.displayName, "My Netflix")
        XCTAssertEqual(saved.category, .user)
        XCTAssertTrue(saved.id.hasPrefix("user_"))

        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.displayName, "My Netflix")
        XCTAssertEqual(loaded.first?.minDurationSeconds ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(loaded.first?.maxDurationSeconds ?? 0, 9.0, accuracy: 1e-9)
        XCTAssertEqual(loaded.first?.cplLimit, 39)
        XCTAssertEqual(loaded.first?.cpsLimit ?? 0, 18.0, accuracy: 1e-9)
        XCTAssertEqual(loaded.first?.gapFrames, 3)
    }

    func testUserPresetRename() {
        let store = makeStore()
        var s = SubtitleDisplaySettings()
        s.cplLimit = 55
        let saved = store.save(name: "Original", from: s)

        store.rename(id: saved.id, to: "Renamed")
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.displayName, "Renamed")
        XCTAssertEqual(loaded.first?.cplLimit, 55, "values must survive rename")
    }

    func testUserPresetRenameIgnoresEmptyName() {
        let store = makeStore()
        let saved = store.save(name: "Keep Me", from: SubtitleDisplaySettings())
        store.rename(id: saved.id, to: "   ")
        XCTAssertEqual(store.loadAll().first?.displayName, "Keep Me")
    }

    func testUserPresetDelete() {
        let store = makeStore()
        let a = store.save(name: "A", from: SubtitleDisplaySettings())
        _ = store.save(name: "B", from: SubtitleDisplaySettings())
        XCTAssertEqual(store.loadAll().count, 2)

        store.delete(id: a.id)
        let remaining = store.loadAll()
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.displayName, "B")
    }

    func testUserPresetSaveEmptyNameDefaults() {
        let store = makeStore()
        let saved = store.save(name: "   ", from: SubtitleDisplaySettings())
        XCTAssertEqual(saved.displayName, "My Preset")
    }

    func testUserPresetApplySetsPresetID() {
        let store = makeStore()
        var s = SubtitleDisplaySettings()
        let saved = store.save(name: "Custom FR", from: SubtitleDisplaySettings())
        saved.apply(to: &s)
        XCTAssertEqual(s.presetID, saved.id)
        XCTAssertFalse(s.useProfileDefaults)
    }

    func testCurrentFindsUserPresetByID() {
        let store = makeStore()
        var s = SubtitleDisplaySettings()
        let saved = store.save(name: "Project X", from: SubtitleDisplaySettings())
        saved.apply(to: &s)
        // `current(for:)` uses `DurationPreset.all` which reads the real
        // UserDefaults store — so we verify via the test store instead.
        let found = store.find(id: saved.id)
        XCTAssertNotNil(found)
        XCTAssertEqual(found?.displayName, "Project X")
    }

    // MARK: - Minimums in frames (register D5 / F13)

    /// Cinema asks for 15 frames at the reel's rate. 15/24 s is 15.6 frames
    /// at 25 fps: stored as seconds, the preset flagged a 15-frame cue there
    /// and the fix stretched it to 16.
    func testDCPMinimumIsFifteenFramesAtEveryRate() {
        for id in ["dcp_smpte", "dcp_interop"] {
            let preset = DurationPreset.bundled.first { $0.id == id }!
            var settings = SubtitleDisplaySettings()
            preset.apply(to: &settings)
            for rate in [FrameRate.fps24, .fps25, .fps30, .fps48, .fps50, .fps60] {
                XCTAssertEqual(settings.minimumFrames(fps: rate.value), 15, "\(id) at \(rate)")
                XCTAssertEqual(settings.minimumSeconds(fps: rate.value), 15 / rate.value, accuracy: 1e-9)
                XCTAssertEqual(preset.timingThresholds(frameRate: rate, fallback: SubtitleDisplaySettings()).minFrames,
                               15, "\(id) at \(rate)")
            }
        }
    }

    /// A minimum in seconds rounds up to frames and a maximum rounds down, so
    /// a cue fixed to the threshold is inside it.
    func testSecondsRoundTowardsTheSafeSide() {
        var settings = SubtitleDisplaySettings()
        settings.minDurationSeconds = 5.0 / 6.0            // 0.8333 s
        settings.maxDurationSeconds = 7.0
        XCTAssertEqual(settings.minimumFrames(fps: 24), 20)                // exact
        XCTAssertEqual(settings.minimumFrames(fps: 25), 21)                // 20.83 → 21
        XCTAssertEqual(settings.maximumFrames(fps: 24), 168)               // exact
        let ntsc = FrameRate.fps23_976.value
        XCTAssertEqual(settings.maximumFrames(fps: ntsc), 167)             // 167.83 → 167
        XCTAssertLessThanOrEqual(Double(settings.maximumFrames(fps: ntsc)) / ntsc, 7.0)
        XCTAssertGreaterThanOrEqual(Double(settings.minimumFrames(fps: 25)) / 25, 5.0 / 6.0)
    }

    /// Picking a seconds preset after a frames preset drops the frame count;
    /// editing MIN in frames keeps one, in seconds drops it.
    func testTheFrameCountFollowsHowTheMinimumWasGiven() {
        var settings = SubtitleDisplaySettings()
        DurationPreset.bundled.first { $0.id == "dcp_smpte" }!.apply(to: &settings)
        XCTAssertEqual(settings.minDurationFrames, 15)
        DurationPreset.bundled.first { $0.id == "netflix" }!.apply(to: &settings)
        XCTAssertNil(settings.minDurationFrames)

        DurationField.commitMinimum(12.0 / 25, unit: .frames, fps: 25, into: &settings)
        XCTAssertEqual(settings.minDurationFrames, 12)
        XCTAssertEqual(settings.minimumFrames(fps: 24), 12, "12 frames, whatever the rate")
        DurationField.commitMinimum(1.0, unit: .seconds, fps: 25, into: &settings)
        XCTAssertNil(settings.minDurationFrames)
    }

    func testTheFrameCountSurvivesSavingAndAnOldBlobHasNone() throws {
        var settings = SubtitleDisplaySettings()
        settings.minDurationFrames = 15
        let decoded = try JSONDecoder().decode(SubtitleDisplaySettings.self,
                                               from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.minDurationFrames, 15)
        let legacy = try JSONDecoder().decode(SubtitleDisplaySettings.self,
                                              from: Data(#"{"minDurationSeconds":0.625}"#.utf8))
        XCTAssertNil(legacy.minDurationFrames)
        XCTAssertEqual(legacy.minimumSeconds(fps: 25), 0.625)
    }

    /// Owner decision 2026-11-10: a preset named ATAA is ATAA — 16 frames,
    /// 5 s, 4 frames between cues, 15 characters per second.
    func testTheATAAPresetsCarryATAAsNumbers() {
        for (id, cpl) in [("ataa_cinema", 40), ("ataa_streaming", 42)] {
            var settings = SubtitleDisplaySettings()
            DurationPreset.bundled.first { $0.id == id }!.apply(to: &settings)
            XCTAssertEqual(settings.minimumFrames(fps: 24), 16, id)
            XCTAssertEqual(settings.minimumFrames(fps: 25), 16, id)
            XCTAssertEqual(settings.maxDurationSeconds, 5.0, id)
            XCTAssertEqual(settings.gapFrames, 4, id)
            XCTAssertEqual(settings.cpsLimit, 15.0, id)
            XCTAssertEqual(settings.cplLimit, cpl, id)
            XCTAssertFalse(settings.useProfileDefaults, id)
        }
    }
}
