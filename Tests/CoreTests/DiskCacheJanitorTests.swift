import XCTest
@testable import AlphaSubCore

final class DiskCacheJanitorTests: XCTestCase {

    private var root: URL!
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let day: TimeInterval = 86_400

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("janitor-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A file of `bytes` last modified `age` before `now`.
    @discardableResult
    private func file(_ name: String, in dir: URL? = nil, bytes: Int = 4096, age: TimeInterval) throws -> URL {
        let url = (dir ?? root).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func testEntriesUnusedPastMaxAgeAreRemoved() throws {
        let old = try file("old.mxf", age: 20 * day)
        let fresh = try file("fresh.mxf", age: 2 * day)
        let policy = DiskCacheJanitor.Policy(maxAge: 14 * day, maxBytes: .max)
        let result = DiskCacheJanitor.sweep(root, policy: policy, now: now)
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(fresh))
        XCTAssertEqual(result.removedEntries, 1)
        XCTAssertGreaterThan(result.freedBytes, 0)
    }

    /// A folder is one entry, as recent as its newest file: a composition
    /// whose folder is old but whose WAV was played yesterday stays.
    func testFolderAgeIsItsNewestFile() throws {
        let folder = root.appendingPathComponent("composition", isDirectory: true)
        try file("a.wav", in: folder, age: 30 * day)
        try file("b.wav", in: folder, age: 1 * day)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-30 * day)],
                                              ofItemAtPath: folder.path)
        DiskCacheJanitor.sweep(root, policy: .init(maxAge: 14 * day, maxBytes: .max), now: now)
        XCTAssertTrue(exists(folder))
    }

    func testOverTheCapTheLeastRecentlyUsedGoFirst() throws {
        let oldest = try file("1.mxf", bytes: 1_000_000, age: 5 * day)
        let middle = try file("2.mxf", bytes: 1_000_000, age: 3 * day)
        let newest = try file("3.mxf", bytes: 1_000_000, age: 2 * day)
        // Room for two of the three.
        let policy = DiskCacheJanitor.Policy(maxAge: 14 * day, maxBytes: 2_500_000)
        DiskCacheJanitor.sweep(root, policy: policy, now: now)
        XCTAssertFalse(exists(oldest))
        XCTAssertTrue(exists(middle))
        XCTAssertTrue(exists(newest))
    }

    /// Something used within the grace period may be playing right now, in
    /// this app or the other: the cap never takes it.
    func testRecentEntriesAreNeverTrimmedForSize() throws {
        let playing = try file("playing.mxf", bytes: 1_000_000, age: 60)
        let policy = DiskCacheJanitor.Policy(maxAge: 14 * day, maxBytes: 10, recentGrace: 3_600)
        DiskCacheJanitor.sweep(root, policy: policy, now: now)
        XCTAssertTrue(exists(playing))
    }

    func testKeptEntriesStayAndStillCountAgainstTheCap() throws {
        let kept = try file("kept.mxf", bytes: 2_000_000, age: 40 * day)
        let other = try file("other.mxf", bytes: 1_000_000, age: 5 * day)
        let policy = DiskCacheJanitor.Policy(maxAge: 14 * day, maxBytes: 2_500_000)
        DiskCacheJanitor.sweep(root, policy: policy, now: now) { $0.lastPathComponent == "kept.mxf" }
        XCTAssertTrue(exists(kept))
        XCTAssertFalse(exists(other), "the kept entry fills the cap, so the other one goes")
    }

    /// Moving the date forward is what keeps a file that is played every day
    /// from ageing out because it was made long ago.
    func testMarkUsedProtectsFromAge() throws {
        let wav = try file("audio.wav", age: 30 * day)
        DiskCacheJanitor.markUsed(wav, now: now)
        DiskCacheJanitor.sweep(root, policy: .init(maxAge: 14 * day, maxBytes: .max), now: now)
        XCTAssertTrue(exists(wav))
    }

    func testTemporaryLeftoversOnlyOursAndOnlyOldEnough() throws {
        let update = try file("AlphaSubUpdate-1.zip", age: 2 * 3_600)
        let updateNow = try file("AlphaSubUpdate-2.zip", age: 60)
        let stageA = try file("alphasub-stagea-x.mov", age: 2 * day)
        let stageARunning = try file("alphasub-stagea-y.mov", age: 600)
        let pem = try file("kdm-recipient-z.pem", age: 3 * day)
        let foreign = try file("somebody-else.tmp", age: 90 * day)
        DiskCacheJanitor.sweepTemporaryLeftovers(in: root, now: now)
        XCTAssertFalse(exists(update))
        XCTAssertTrue(exists(updateNow), "an update downloading now")
        XCTAssertFalse(exists(stageA))
        XCTAssertTrue(exists(stageARunning), "a burn-in running now, maybe in the other app")
        XCTAssertFalse(exists(pem))
        XCTAssertTrue(exists(foreign), "not ours")
    }
}
