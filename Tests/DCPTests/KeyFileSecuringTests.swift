import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

// MARK: - An encrypted package is never left without its keys
//
// The key file's destinations were written one after the other and the first
// failure skipped the rest: with "beside the package" off and the key folder
// unreachable, the keystore copy was never attempted, and the export finished
// with an encrypted package whose keys existed nowhere on disk — and a warning.
//
// Now every destination is tried on its own, the key file goes beside the
// package as a last resort when no chosen destination could be written, and
// when even that fails the export fails.
//
// "Unreachable" here is a path whose parent is a file, or a read-only folder.

final class KeyFileSecuringTests: XCTestCase {

    private var scratch: URL!
    private var outDir: URL!
    private var packageURL: URL!
    private var readOnly: [URL] = []
    private let fm = FileManager.default
    private lazy var packageName = "AQuietSea_FTR_S_EN-FR_INT_51_2K_XYZ_20261214_DEMO_SMPTE_OV_\(UUID().uuidString.prefix(8))"
    private let keyHex = String(repeating: "5a", count: 16)

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("alphashared-keysecure-\(UUID().uuidString)")
        outDir = scratch.appendingPathComponent("out")
        packageURL = outDir.appendingPathComponent(packageName)
        try fm.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: scratch.appendingPathComponent("a-file"))
        DCPKeyBundle.keystoreDirectoryOverride = scratch.appendingPathComponent("DCPKeys")
        registerAllFormats()
    }

    override func tearDown() {
        for url in readOnly {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        DCPKeyBundle.keystoreDirectoryOverride = nil
        if let scratch { try? fm.removeItem(at: scratch) }
    }

    /// A path no folder can be created at: its parent is a file.
    private var unreachable: URL { scratch.appendingPathComponent("a-file/keys") }

    private func makeStoreUnreachable() {
        DCPKeyBundle.keystoreDirectoryOverride = scratch.appendingPathComponent("a-file/DCPKeys")
    }

    private func makeReadOnly(_ url: URL) throws {
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url.path)
        readOnly.append(url)
    }

    private func bundle() -> DCPKeyBundle {
        DCPKeyBundle(packageName: packageName,
                     contentTitle: "AQuietSea",
                     createdISO8601: "2026-12-14T10:00:00+00:00",
                     keys: [DCPKeyBundle.Key(keyType: "MDSK", keyID: UUID(), keyHex: keyHex,
                                             cplID: UUID(), assetID: UUID(), reelID: UUID(),
                                             annotationText: "subtitle", cplName: "AQuietSea")],
                     isInterop: false)
    }

    private var besideFile: URL { outDir.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName)) }
    private var storeFiles: [URL] { DCPKeyBundle.storedFiles(forPackage: packageName) }
    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    private func destinations(beside: Bool, folder: URL?) -> DCPKeyBundle.DigestDestinations {
        .init(besidePackage: beside, folder: folder)
    }

    private func failed(_ report: DCPKeyBundle.KeyFileReport) -> [DCPKeyBundle.KeyFileDestination] {
        report.failures.map(\.destination)
    }

    // MARK: Each combination, on the bundle

    func testBesideOnStoreReachable() throws {
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertTrue(exists(besideFile))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertFalse(report.savedBesidePackageAsLastResort)
    }

    func testBesideOnStoreUnreachable() throws {
        makeStoreUnreachable()
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertTrue(exists(besideFile))
        XCTAssertEqual(failed(report), [.keystore])
        XCTAssertEqual(report.written, [besideFile])
    }

    /// Beside the package failing no longer skips the keystore.
    func testBesideFailingStillReachesTheStore() throws {
        try makeReadOnly(outDir)
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertFalse(exists(besideFile))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertEqual(failed(report), [.besidePackage])
        XCTAssertFalse(report.savedBesidePackageAsLastResort)
    }

    func testBesideFailingAndStoreUnreachableThrows() throws {
        try makeReadOnly(outDir)
        makeStoreUnreachable()
        XCTAssertThrowsError(try bundle().secure(besides: packageURL,
                                                 destinations: destinations(beside: true, folder: nil))) {
            assertNotSaved($0)
        }
    }

    /// The reviewer's case: beside off, key folder unreachable. The keystore
    /// copy used to be skipped, leaving the keys nowhere.
    func testFolderUnreachableBesideOffStillReachesTheStore() throws {
        let report = try bundle().secure(besides: packageURL,
                                         destinations: destinations(beside: false, folder: unreachable))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertFalse(exists(besideFile), "the store held the keys, so beside stays off")
        XCTAssertEqual(failed(report), [.folder(unreachable)])
        XCTAssertFalse(report.savedBesidePackageAsLastResort)
    }

    func testFolderReachableStoreUnreachable() throws {
        let vault = scratch.appendingPathComponent("vault")
        makeStoreUnreachable()
        let report = try bundle().secure(besides: packageURL,
                                         destinations: destinations(beside: false, folder: vault))
        XCTAssertTrue(exists(vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))))
        XCTAssertFalse(exists(besideFile))
        XCTAssertEqual(failed(report), [.keystore])
        XCTAssertFalse(report.savedBesidePackageAsLastResort)
    }

    func testFolderAndStoreUnreachableFallsBackToBesideThePackage() throws {
        makeStoreUnreachable()
        let report = try bundle().secure(besides: packageURL,
                                         destinations: destinations(beside: false, folder: unreachable))
        XCTAssertTrue(exists(besideFile))
        XCTAssertTrue(report.savedBesidePackageAsLastResort)
        XCTAssertEqual(failed(report), [.folder(unreachable), .keystore])
        XCTAssertEqual(report.written, [besideFile])
    }

    func testNoFolderStoreUnreachableBesideOffFallsBackToBesideThePackage() throws {
        makeStoreUnreachable()
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: false, folder: nil))
        XCTAssertTrue(exists(besideFile))
        XCTAssertTrue(report.savedBesidePackageAsLastResort)
    }

    func testEverythingUnreachableThrows() throws {
        try makeReadOnly(outDir)
        makeStoreUnreachable()
        XCTAssertThrowsError(try bundle().secure(besides: packageURL,
                                                 destinations: destinations(beside: false, folder: unreachable))) {
            assertNotSaved($0)
        }
        XCTAssertFalse(exists(besideFile))
    }

    /// `write(besides:)` keeps its shape: the files, or a throw when there
    /// are none.
    func testWriteReturnsWhatSecureWrote() throws {
        let written = try bundle().write(besides: packageURL,
                                         destinations: destinations(beside: false, folder: unreachable))
        XCTAssertEqual(written, storeFiles)
    }

    private func assertNotSaved(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case DCPKeyBundle.KeyFileError.notSaved(let url, let reasons) = error else {
            return XCTFail("unexpected \(error)", file: file, line: line)
        }
        XCTAssertEqual(url, packageURL, file: file, line: line)
        XCTAssertFalse(reasons.isEmpty, file: file, line: line)
        let text = error.localizedDescription
        XCTAssertTrue(text.contains(packageURL.path), "says where the encrypted package was left",
                      file: file, line: line)
        XCTAssertFalse(text.lowercased().contains(keyHex), "never the key", file: file, line: line)
        XCTAssertFalse("\(error)".lowercased().contains(keyHex), file: file, line: line)
    }

    // MARK: Through the writer

    private func track() -> Track {
        var t = Track(name: "FR", language: LanguageCode("fr"))
        t.frameRate = .fps24
        t.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                textBlocks: [TextBlock(plainText: "Une mer tranquille")])]
        return t
    }

    /// A subtitle-only encrypted OV: no picture or sound to rewrap, so it
    /// encrypts in milliseconds.
    private func request(beside: Bool, folder: URL?) -> DCPPackageWriter.Request {
        var r = DCPPackageWriter.Request(
            packageName: packageName, contentKind: "test", standard: .smpte,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "AQuietSea_FR",
                reels: [DCPPackageWriter.ReelSubtitles(track: track())])],
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(fullContentTitle: "AQuietSea",
                                                           pictureWidth: 2048, pictureHeight: 858),
            encrypt: true)
        r.keyDestinations = destinations(beside: beside, folder: folder)
        return r
    }

    private func writerOutDir() throws -> URL {
        // The writer creates the package folder itself.
        try fm.removeItem(at: packageURL)
        return outDir
    }

    func testWriterReachesTheStoreWhenTheFolderIsUnreachable() throws {
        let result = try DCPPackageWriter.write(request(beside: false, folder: unreachable),
                                                into: try writerOutDir())
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertFalse(exists(besideFile))
        XCTAssertFalse(result.contentKeys.isEmpty)
        XCTAssertTrue(result.warnings.contains { $0.contains(unreachable.path) },
                      "the folder that failed is named: \(result.warnings)")
    }

    func testWriterFallsBackToBesideThePackageAndSaysSo() throws {
        makeStoreUnreachable()
        let result = try DCPPackageWriter.write(request(beside: false, folder: unreachable),
                                                into: try writerOutDir())
        XCTAssertTrue(exists(besideFile))
        XCTAssertTrue(result.warnings.contains { $0.contains("although that option is off") },
                      "\(result.warnings)")
    }

    /// Nothing writable: the export fails, naming the package it left.
    func testWriterFailsWhenTheKeysCanBeSavedNowhere() throws {
        makeStoreUnreachable()
        var r = request(beside: true, folder: nil)
        let out = try writerOutDir()
        // Once the package folder exists, take away the right to create
        // anything else beside it: the package itself stays writable.
        let lock = DirectoryLock(directory: outDir, once: packageURL)
        readOnly.append(outDir)   // so tearDown restores it
        r.isCancelled = { lock.lockIfReady(); return false }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) { error in
            guard case DCPKeyBundle.KeyFileError.notSaved(let url, _) = error else {
                return XCTFail("unexpected \(error)")
            }
            XCTAssertEqual(url.standardizedFileURL.path, packageURL.standardizedFileURL.path)
            XCTAssertTrue(error.localizedDescription.contains(packageURL.lastPathComponent))
            XCTAssertNil(error.localizedDescription.range(of: "[0-9a-fA-F]{32}", options: .regularExpression),
                         "no key material")
        }
        XCTAssertTrue(lock.locked, "the lock ran after the package folder existed")
        XCTAssertFalse(exists(besideFile))
    }
}

/// Makes `directory` read-only the first time it is asked after `once` exists.
private final class DirectoryLock: @unchecked Sendable {
    let directory: URL
    let once: URL
    private(set) var locked = false
    init(directory: URL, once: URL) { self.directory = directory; self.once = once }
    func lockIfReady() {
        guard !locked, FileManager.default.fileExists(atPath: once.path) else { return }
        locked = true
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    }
}
