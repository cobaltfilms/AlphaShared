import XCTest

extension XCTestCase {
    /// A `UserDefaults` suite that exists only for this test: named by an
    /// absolute path, so its plist is written into a fresh temporary folder,
    /// never into the user's ~/Library/Preferences (plain suite names such as
    /// "alphasub.tests.<uuid>" left a file there on every run). The folder
    /// and the suite are removed when the test ends.
    func temporaryDefaults(_ label: String = "defaults") -> UserDefaults {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = folder.appendingPathComponent("defaults").path
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("could not create a temporary defaults suite")
            return UserDefaults()
        }
        addTeardownBlock {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        return defaults
    }
}
