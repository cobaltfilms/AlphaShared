import XCTest
import AlphaSubCore
@testable import AlphaSubUI

final class SettingsStoreTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "alphasub.tests")!
        defaults.removePersistentDomain(forName: "alphasub.tests")
    }

    func testLoadReturnsDefaultsWhenEmpty() {
        let store = SubtitleSettingsStore(defaults: defaults)
        XCTAssertEqual(store.loadAppearance(), SubtitleAppearance())
        XCTAssertEqual(store.loadDisplaySettings(), SubtitleDisplaySettings())
    }

    func testPersistAndLoadRoundTrip() {
        let store = SubtitleSettingsStore(defaults: defaults)
        var a = SubtitleAppearance(); a.fontSize = 33
        var d = SubtitleDisplaySettings(); d.vPosition = 11
        store.persist(appearance: a, displaySettings: d)
        XCTAssertEqual(store.loadAppearance().fontSize, 33)
        XCTAssertEqual(store.loadDisplaySettings().vPosition, 11)
    }

    func testCorruptDataFallsBackToDefaults() {
        defaults.set(Data("not json".utf8), forKey: SubtitleSettingsStore.appearanceKey)
        let store = SubtitleSettingsStore(defaults: defaults)
        XCTAssertEqual(store.loadAppearance(), SubtitleAppearance())
    }

    func testColorManagedDefaultsTrueWhenUnset() {
        XCTAssertTrue(SubtitleSettingsStore(defaults: defaults).colorManagedVideo)
    }

    func testColorManagedPersists() {
        let store = SubtitleSettingsStore(defaults: defaults)
        store.colorManagedVideo = false
        XCTAssertFalse(SubtitleSettingsStore(defaults: defaults).colorManagedVideo)
    }

    func testActivePictureInsetsPersistPerVideoPath() {
        let store = SubtitleSettingsStore(defaults: defaults)
        let insets = PlayerMath.ActivePictureInsets(top: 138, bottom: 138, left: 0, right: 0)
        store.persistActivePictureInsets(insets, forVideoPath: "/movies/a.mov")
        XCTAssertEqual(store.loadActivePictureInsets(forVideoPath: "/movies/a.mov"), insets)
        // Different file: untouched default.
        XCTAssertTrue(store.loadActivePictureInsets(forVideoPath: "/movies/b.mov").isZero)
    }

    func testZeroInsetsRemoveTheEntry() {
        let store = SubtitleSettingsStore(defaults: defaults)
        store.persistActivePictureInsets(.init(top: 10), forVideoPath: "/m.mov")
        store.persistActivePictureInsets(.init(), forVideoPath: "/m.mov")
        XCTAssertNil(defaults.data(forKey: SubtitleSettingsStore.activePictureKeyPrefix + "/m.mov"))
    }
}
