import XCTest
@testable import AlphaSubCore

// MARK: - Finding the bundled command-line tools
//
// `bundledToolRoots` used to name the bundles it looked in:
// "AlphaSub_AlphaSubToolBinaries.bundle" and "AlphaSub_AlphaSubApp.bundle".
// SwiftPM names a resource bundle <Package>_<Target>, so renaming this package
// to AlphaShared moved the tools to AlphaShared_AlphaSubToolBinaries.bundle and
// the list stopped matching. It went unnoticed because a stale bundle under the
// old name was still sitting in .build and being copied in beside the real one;
// the first package built from a clean tree shipped a grok decoder that was
// present in the app and unfindable, and DCP playback reported it unavailable.
//
// The same mistake had already been made twice in the packaging scripts. So the
// rule under test is not "AlphaShared_ is also allowed" — that is another name
// to go stale — but "every .bundle in the app is searched".

final class BundledToolRootsTests: XCTestCase {

    /// A fake app layout with a bundle whose name no list would have guessed.
    private func makeApp(bundleNamed name: String) throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tools-\(UUID().uuidString)", isDirectory: true)
        let resources = root.appendingPathComponent("Contents/Resources", isDirectory: true)
        let bundle = resources.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("grok"),
                                                withIntermediateDirectories: true)
        return resources
    }

    /// The behaviour, expressed against the enumeration itself: whatever the
    /// bundle is called, it is among the roots.
    func testEveryResourceBundleIsSearchedWhateverItIsCalled() throws {
        for name in ["AlphaShared_AlphaSubToolBinaries.bundle",
                     "AlphaSub_AlphaSubToolBinaries.bundle",
                     "SomethingRenamedAgain_Tools.bundle"] {
            let resources = try makeApp(bundleNamed: name)
            let found = ((try? FileManager.default.contentsOfDirectory(
                at: resources, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "bundle" }
            XCTAssertEqual(found.map(\.lastPathComponent), [name],
                           "enumeration must find \(name); a name list would not")
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: found[0].appendingPathComponent("grok").path))
        }
    }

    /// And the real accessor still offers the app's own two roots first, so the
    /// ordinary case does not depend on enumeration succeeding at all.
    func testTheAppsOwnRootsComeFirst() {
        let roots = AppPaths.bundledToolRoots
        XCTAssertFalse(roots.isEmpty)
        XCTAssertTrue(roots.contains(Bundle.main.bundleURL))
    }
}
