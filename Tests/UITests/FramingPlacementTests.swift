import XCTest
import AlphaSubCore
@testable import AlphaSubUI

/// A 2.39 film delivered in a 1.78 master was captioned against the whole
/// frame: the first line sat half in the black bar. With a framing guide set,
/// subtitles are laid out inside the framing.
final class FramingPlacementTests: XCTestCase {

    private let hd = CGSize(width: 1920, height: 1080)

    func testA239GuideInsetsAnHDFrameByItsBars() {
        let insets = ViewerGuidesGeometry.subtitleInsets(explicit: .init(), framingRatio: 2.39,
                                                         naturalSize: hd, displayAspect: 1920.0 / 1080.0)
        // 1080 × (1 − 1.778/2.39) / 2 = 138.3: a 2.39 image is 1920×803 in HD.
        XCTAssertEqual(insets, PlayerMath.ActivePictureInsets(top: 138, bottom: 138, left: 0, right: 0))
        // On screen, the subtitle area is then the 2.39 picture.
        let area = PlayerMath.activeRect(picture: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                         insets: insets, videoNaturalSize: hd)
        XCTAssertEqual(area.width / area.height, 2.39, accuracy: 0.01)
    }

    func testANarrowerGuideInsetsTheSides() {
        let insets = ViewerGuidesGeometry.subtitleInsets(explicit: .init(), framingRatio: 1.33,
                                                         naturalSize: hd, displayAspect: nil)
        // 1920 × (1 − 1.33/1.778) / 2 = 241.8
        XCTAssertEqual(insets, PlayerMath.ActivePictureInsets(top: 0, bottom: 0, left: 242, right: 242))
    }

    func testNoGuideOrTheFramesOwnRatioLeavesTheMarkedBarsAlone() {
        let marked = PlayerMath.ActivePictureInsets(top: 10, bottom: 12, left: 0, right: 0)
        XCTAssertEqual(ViewerGuidesGeometry.subtitleInsets(explicit: marked, framingRatio: nil,
                                                           naturalSize: hd, displayAspect: nil), marked)
        // 1.78 over a 16:9 frame implies no bars (within 1 %), not a 1-line sliver.
        XCTAssertEqual(ViewerGuidesGeometry.subtitleInsets(explicit: marked, framingRatio: 1.78,
                                                           naturalSize: hd, displayAspect: nil), marked)
    }

    func testMarkedBarsAndTheGuideIntersect() {
        // Bars marked with the ruler, larger than the guide's at the bottom.
        let marked = PlayerMath.ActivePictureInsets(top: 100, bottom: 160, left: 4, right: 0)
        let insets = ViewerGuidesGeometry.subtitleInsets(explicit: marked, framingRatio: 2.39,
                                                         naturalSize: hd, displayAspect: nil)
        XCTAssertEqual(insets, PlayerMath.ActivePictureInsets(top: 138, bottom: 160, left: 4, right: 0))
    }

    func testAnAnamorphicRasterIsFramedInDisplaySpace() {
        // 1440×1080 shown 16:9: the guide follows what is seen, not the raster.
        let insets = ViewerGuidesGeometry.subtitleInsets(explicit: .init(), framingRatio: 2.39,
                                                         naturalSize: CGSize(width: 1440, height: 1080),
                                                         displayAspect: 16.0 / 9.0)
        XCTAssertEqual(insets.top, 138)
        XCTAssertEqual(insets.left, 0)
    }

    @MainActor
    func testTheGuideCanBeHiddenAndStaysHidden() {
        let suite = "framing-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = ViewerGuideSettings(defaults: defaults)
        XCTAssertTrue(settings.showsRatioGuide, "shown by default")
        settings.ratioGuideLabel = "2.39"
        settings.showsRatioGuide = false
        let reread = ViewerGuideSettings(defaults: defaults)
        XCTAssertFalse(reread.showsRatioGuide)
        XCTAssertEqual(reread.ratioGuide?.ratio, 2.39, "hidden is still defined")
    }
}
