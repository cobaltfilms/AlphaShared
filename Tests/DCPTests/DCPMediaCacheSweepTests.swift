import XCTest
@testable import AlphaSubCore
@testable import AlphaSubDCPRead

/// The extracted-sound cache in Application Support kept every composition's
/// WAV for ever (8.4 GB on one Mac, almost all of it from projects long gone).
/// These drive `sweepCache` against a scratch root, never the real one.
final class DCPMediaCacheSweepTests: XCTestCase {

    private var root: URL!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dcpmedia-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func file(_ path: String, bytes: Int = 4096, age: TimeInterval) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func setAge(_ path: String, _ age: TimeInterval) throws {
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)],
                                              ofItemAtPath: root.appendingPathComponent(path).path)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    func testCrashLeftoversGoButTheFinishedWAVStays() throws {
        try file("a/audio-stereo-abc.wav", age: 2 * day)
        try file("a/audio-stereo.raw", age: 2 * day)
        try file("a/decrypt-1234.wav", age: 2 * day)
        try file("a/proxy-partial.mp4", age: 2 * day)
        try setAge("a", 2 * day)
        DCPMediaExtractor.sweepCache(policy: .init(maxAge: 14 * day, maxBytes: .max), now: now, root: root)
        XCTAssertTrue(exists("a/audio-stereo-abc.wav"))
        XCTAssertFalse(exists("a/audio-stereo.raw"))
        XCTAssertFalse(exists("a/decrypt-1234.wav"), "decrypted essence must not outlive a crash")
        XCTAssertFalse(exists("a/proxy-partial.mp4"))
    }

    /// An extraction running now, in this app or AlphaSUB, writes these too.
    func testScratchOfARunningExtractionIsLeftAlone() throws {
        try file("b/audio-stereo.raw", age: 120)
        try file("b/decrypt-5678.wav", age: 120)
        DCPMediaExtractor.sweepCache(policy: .init(maxAge: 14 * day, maxBytes: .max), now: now, root: root)
        XCTAssertTrue(exists("b/audio-stereo.raw"))
        XCTAssertTrue(exists("b/decrypt-5678.wav"))
    }

    func testOldAndEmptyCompositionFoldersGo() throws {
        try file("old/audio-stereo-abc.wav", age: 40 * day)
        try setAge("old", 40 * day)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try setAge("empty", 3 * day)
        try file("recent/audio-stereo-def.wav", age: 1 * day)
        DCPMediaExtractor.sweepCache(policy: .init(maxAge: 14 * day, maxBytes: .max), now: now, root: root)
        XCTAssertFalse(exists("old"))
        XCTAssertFalse(exists("empty"))
        XCTAssertTrue(exists("recent/audio-stereo-def.wav"))
    }

    /// The composition just extracted is never the one trimmed for size.
    func testTheCompositionBeingPlayedIsKept() throws {
        let composition = DCPComposition(standard: .smpte, title: "Test")
        let kept = composition.uuid.uuidString.lowercased()
        try file("\(kept)/audio-stereo-abc.wav", bytes: 2_000_000, age: 10 * day)
        try setAge(kept, 10 * day)
        try file("other/audio-stereo-def.wav", bytes: 1_000_000, age: 5 * day)
        try setAge("other", 5 * day)
        DCPMediaExtractor.sweepCache(policy: .init(maxAge: 14 * day, maxBytes: 1_500_000),
                                     keeping: composition, now: now, root: root)
        XCTAssertTrue(exists("\(kept)/audio-stereo-abc.wav"))
        XCTAssertFalse(exists("other"))
    }
    /// A test that extracts a composition's sound wrote it where the apps
    /// keep theirs: nine folders from one run of AlphaDCP's suite
    /// (2026-12-30). Under a test runner the cache is the run's own.
    func testUnderATestRunnerTheMediaCacheIsTheRunsOwn() {
        let real = AppPaths.applicationSupportDirectory.standardizedFileURL.path
        let temp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let composition = DCPComposition(standard: .smpte, title: "Film", editRateNum: 24, editRateDen: 1)
        for folder in [DCPMediaExtractor.cacheRoot, DCPMediaExtractor.cacheDirectory(for: composition)] {
            let path = folder.standardizedFileURL.path
            XCTAssertFalse(path.hasPrefix(real), "\(path) is under the real Application Support")
            XCTAssertTrue(path.hasPrefix(temp), "\(path) is not under the temporary folder")
        }
    }
}
