import XCTest
import AlphaSubRender
@testable import AlphaSubVideoExport

/// AlphaDCP hides the vertical and square social presets; AlphaSUB shows them.
/// One catalogue, filtered where it is displayed.
///
/// The filter is a display concern on purpose. `PresetCatalog`'s bitrate, GOP
/// and faststart numbers are platform-research artifacts, and a second copy for
/// the second app would drift the moment one side learned something the other
/// did not — so what is pinned here is that filtering does not become forking.
@MainActor
final class VerticalPresetFilterTests: XCTestCase {

    private let verticalAspects: Set<AspectVariant> = [.v9x16, .square1x1, .v4x5]

    private func presets(excludingVertical: Bool) -> [ExportPreset] {
        let model = VideoExportModel()
        model.excludesVerticalPresets = excludingVertical
        return model.groupedPresets.flatMap(\.presets)
    }

    func testCinemaHostSeesNoVerticalOrSquarePresets() {
        let shown = presets(excludingVertical: true)
        XCTAssertFalse(shown.isEmpty, "filtering must not empty the sidebar")
        for preset in shown {
            XCTAssertFalse(verticalAspects.contains(preset.aspect),
                           "\(preset.id) is \(preset.aspect) and should be hidden")
        }
    }

    /// The other half: AlphaSUB is unaffected, and the presets really do exist
    /// to be filtered — a test that passed because the catalogue had no
    /// verticals would prove nothing.
    func testSubtitlingHostStillSeesThemAndThereAreSomeToSee() {
        let shown = presets(excludingVertical: false)
        let verticals = shown.filter { verticalAspects.contains($0.aspect) }
        XCTAssertGreaterThanOrEqual(verticals.count, 5,
                                    "the catalogue should carry the social presets")
    }

    /// Hiding is not deleting. The full catalogue is unchanged either way, so
    /// a preset an operator saved earlier still resolves.
    func testTheCatalogueItselfIsNeverFiltered() {
        let model = VideoExportModel()
        let before = model.allPresets.count
        model.excludesVerticalPresets = true
        XCTAssertEqual(model.allPresets.count, before)
        XCTAssertTrue(model.allPresets.contains { verticalAspects.contains($0.aspect) })
    }

    /// Search and the filter have to compose: searching "reels" in AlphaDCP
    /// must not surface a vertical the sidebar otherwise hides.
    func testSearchCannotReachAHiddenPreset() {
        let model = VideoExportModel()
        model.excludesVerticalPresets = true
        model.searchText = "reels"
        for preset in model.groupedPresets.flatMap(\.presets) {
            XCTAssertFalse(verticalAspects.contains(preset.aspect),
                           "\(preset.id) reached the sidebar through search")
        }
    }
}
