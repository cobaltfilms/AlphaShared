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
// Now every chosen destination is tried on its own and each copy is read back;
// a destination that was not chosen is never written (no last resort beside
// the package); the keys are secured before the CPL, PKL and ASSETMAP, after a
// check made before any essence; and a failure after that undoes this export's
// key files.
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
        for url in readOnly + [outDir].compactMap({ $0 }) {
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

    private func bundle(_ name: String? = nil, keyHex: String? = nil) -> DCPKeyBundle {
        DCPKeyBundle(packageName: name ?? packageName,
                     contentTitle: "AQuietSea",
                     createdISO8601: "2026-12-14T10:00:00+00:00",
                     keys: [DCPKeyBundle.Key(keyType: "MDSK", keyID: UUID(), keyHex: keyHex ?? self.keyHex,
                                             cplID: UUID(), assetID: UUID(), reelID: UUID(),
                                             annotationText: "subtitle", cplName: "AQuietSea")],
                     isInterop: false)
    }

    private var besideFile: URL { outDir.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName)) }
    private var storeFiles: [URL] { DCPKeyBundle.storedFiles(forPackage: packageName) }
    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    private func names(in url: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }

    private func destinations(beside: Bool, folder: URL?, easy: Bool = false) -> DCPKeyBundle.DigestDestinations {
        .init(besidePackage: beside, folder: folder, alsoEasyDCPCompatible: easy)
    }

    private func failed(_ report: DCPKeyBundle.KeyFileReport) -> [DCPKeyBundle.KeyFileDestination] {
        report.failures.map(\.destination)
    }

    /// The file holds every key of `b`, with its value, and only its owner
    /// can read it.
    private func assertHoldsTheKeys(_ url: URL, of b: DCPKeyBundle,
                                    file: StaticString = #filePath, line: UInt = #line) throws {
        let back = try DCPKeyBundle.loadAny(from: url)
        XCTAssertTrue(back.covers(try b.validated()), "\(url.lastPathComponent)", file: file, line: line)
        let mode = (try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(mode, 0o600, file: file, line: line)
    }

    private func assertNotSaved(_ error: Error, left expected: DCPKeyBundle.LeftOnDisk,
                                file: StaticString = #filePath, line: UInt = #line) {
        guard case DCPKeyBundle.KeyFileError.notSaved(let reasons, let left) = error else {
            return XCTFail("unexpected \(error)", file: file, line: line)
        }
        XCTAssertFalse(reasons.isEmpty, file: file, line: line)
        XCTAssertEqual(left, expected, file: file, line: line)
        for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
            XCTAssertNil(text.range(of: "[0-9a-fA-F]{32}", options: .regularExpression),
                         "never key material: \(text)", file: file, line: line)
        }
    }

    // MARK: Each combination, on the bundle

    func testBesideOnStoreReachable() throws {
        let b = bundle()
        let (report, undo) = try b.secureUndoably(besides: packageURL,
                                                  destinations: destinations(beside: true, folder: nil))
        try assertHoldsTheKeys(besideFile, of: b)
        XCTAssertEqual(storeFiles.count, 1)
        try assertHoldsTheKeys(storeFiles[0], of: b)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertEqual(report.savedTo, [.besidePackage, .keystore])
        XCTAssertEqual(undo.created.map(\.url), [besideFile], "the store entry is not the export's to undo")
    }

    func testBesideOnStoreUnreachable() throws {
        makeStoreUnreachable()
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertTrue(exists(besideFile))
        XCTAssertEqual(failed(report), [.keystore])
        XCTAssertEqual(report.savedTo, [.besidePackage])
    }

    /// Beside the package failing no longer skips the keystore.
    func testBesideFailingStillReachesTheStore() throws {
        try makeReadOnly(outDir)
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertFalse(exists(besideFile))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertEqual(failed(report), [.besidePackage])
    }

    func testBesideFailingAndStoreUnreachableThrows() throws {
        try makeReadOnly(outDir)
        makeStoreUnreachable()
        XCTAssertThrowsError(try bundle().secure(besides: packageURL,
                                                 destinations: destinations(beside: true, folder: nil))) {
            assertNotSaved($0, left: .noKeyFile)
        }
    }

    /// The reviewer's case: beside off, key folder unreachable. The keystore
    /// copy used to be skipped, leaving the keys nowhere.
    func testFolderUnreachableBesideOffStillReachesTheStore() throws {
        let report = try bundle().secure(besides: packageURL,
                                         destinations: destinations(beside: false, folder: unreachable))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertFalse(exists(besideFile), "beside is off")
        XCTAssertEqual(failed(report), [.folder(unreachable)])
        XCTAssertEqual(report.savedTo, [.keystore])
    }

    func testBesideOnFolderFailing() throws {
        let report = try bundle().secure(besides: packageURL,
                                         destinations: destinations(beside: true, folder: unreachable))
        XCTAssertTrue(exists(besideFile))
        XCTAssertEqual(storeFiles.count, 1)
        XCTAssertEqual(failed(report), [.folder(unreachable)])
        XCTAssertEqual(report.savedTo, [.besidePackage, .keystore])
    }

    func testFolderReachableStoreUnreachable() throws {
        let vault = scratch.appendingPathComponent("vault")
        let b = bundle()
        makeStoreUnreachable()
        let report = try b.secure(besides: packageURL, destinations: destinations(beside: false, folder: vault))
        try assertHoldsTheKeys(vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName)), of: b)
        XCTAssertFalse(exists(besideFile))
        XCTAssertEqual(failed(report), [.keystore])
    }

    /// Fail closed: with beside off, the keys are never written beside the
    /// package — on a delivery drive that is the drive — whatever else fails.
    func testBesideOffEverythingElseFailingThrowsAndWritesNothingBeside() throws {
        makeStoreUnreachable()
        for folder in [unreachable, nil] as [URL?] {
            XCTAssertThrowsError(try bundle().secure(besides: packageURL,
                                                     destinations: destinations(beside: false, folder: folder))) {
                assertNotSaved($0, left: .noKeyFile)
            }
            XCTAssertEqual(names(in: outDir), [packageName], "nothing beside the package")
        }
    }

    /// The easyDCP copy failing does not undo our own copy beside it: the
    /// destination holds the keys, and the failure is reported.
    func testTheEasyDCPCopyFailingIsReportedAndOurCopyStays() throws {
        // A name whose `-easyDCP.dcpdig` file cannot exist while its
        // `.dcpdig` can: the temporary file PrivateFiles writes first is 43
        // bytes longer than its final name, and a file name stops at 255.
        let longName = String(repeating: "A", count: 200)
        let pkg = outDir.appendingPathComponent(longName)
        let b = bundle(longName)
        let report = try b.secure(besides: pkg, destinations: destinations(beside: true, folder: nil, easy: true))
        let native = outDir.appendingPathComponent(DCPKeyBundle.digestFilename(for: longName))
        try assertHoldsTheKeys(native, of: b)
        XCTAssertFalse(exists(outDir.appendingPathComponent(DCPKeyBundle.easyDCPDigestFilename(for: longName))))
        XCTAssertTrue(report.savedTo.contains(.besidePackage))
        XCTAssertTrue(report.failures.contains { $0.destination == .besidePackage }, "\(report.failures)")
        XCTAssertFalse(names(in: outDir).contains { $0.hasSuffix(".tmp") }, "no temporary file left")
    }

    func testEasyDCPCopyContentWhenItWorks() throws {
        let b = bundle()
        _ = try b.secure(besides: packageURL, destinations: destinations(beside: true, folder: nil, easy: true))
        let easy = outDir.appendingPathComponent(DCPKeyBundle.easyDCPDigestFilename(for: packageName))
        try assertHoldsTheKeys(easy, of: b)
        XCTAssertTrue(try String(contentsOf: easy, encoding: .utf8).contains("FHG_DCP_DIGEST"))
    }

    /// Read back: a file that does not give every key back is not counted,
    /// and one this call created is removed.
    func testAFileThatDoesNotReadBackIsNotWritten() throws {
        let b = try bundle().validated()
        let other = try bundle(keyHex: String(repeating: "c3", count: 16)).validated()
        let url = outDir.appendingPathComponent("check.dcpdig")
        XCTAssertThrowsError(try b.writeVerified(Data(other.dcpDigXML().utf8), to: url, created: true)) {
            guard case DCPKeyBundle.KeyFileError.notVerified = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(exists(url))
    }

    // MARK: write(besides:) keeps its contract

    func testWriteThrowsWhenAChosenDestinationFailed() throws {
        XCTAssertThrowsError(try bundle().write(besides: packageURL,
                                                destinations: destinations(beside: false, folder: unreachable))) {
            guard case DCPKeyBundle.KeyFileError.partlySaved(let written, let reasons) = $0 else {
                return XCTFail("\($0)")
            }
            XCTAssertEqual(written, self.storeFiles, "the store copy was still written, and is named")
            XCTAssertEqual(reasons.count, 1)
        }
        makeStoreUnreachable()
        XCTAssertThrowsError(try bundle().write(besides: packageURL,
                                                destinations: destinations(beside: false, folder: nil))) {
            assertNotSaved($0, left: .noKeyFile)
        }
        XCTAssertFalse(exists(besideFile), "never a silent copy beside the package")
    }

    func testWriteReturnsTheFilesWhenEveryDestinationTookThem() throws {
        let written = try bundle().write(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertEqual(written, [besideFile] + storeFiles)
    }

    // MARK: The check before any essence

    func testTheCheckRefusesWhenNoDestinationCanTakeAFile() throws {
        try makeReadOnly(outDir)
        makeStoreUnreachable()
        XCTAssertThrowsError(try DCPKeyBundle.checkDestinations(
            besides: packageURL, destinations: destinations(beside: true, folder: unreachable))) {
            assertNotSaved($0, left: .nothing)
        }
    }

    func testTheCheckPassesOnOneDestinationAndLeavesNoFile() throws {
        let vault = scratch.appendingPathComponent("vault")
        makeStoreUnreachable()
        let failures = try DCPKeyBundle.checkDestinations(
            besides: packageURL, destinations: destinations(beside: true, folder: vault))
        XCTAssertEqual(failures.map(\.destination), [.keystore])
        XCTAssertEqual(names(in: outDir), [packageName])
        XCTAssertEqual(names(in: vault), [])
    }

    // MARK: Undoing: only what is ours, never in place

    private func assertNoKeyMaterial(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
            XCTAssertNil(text.range(of: "[0-9a-fA-F]{32}", options: .regularExpression),
                         "never key material: \(text)", file: file, line: line)
        }
    }

    /// Two exports of the same package name share a key folder. A secures
    /// its file; B moves it aside and writes its own; A then fails. A's
    /// rollback removes A's file where B put it and leaves B's untouched.
    func testARollbackNeverRemovesAnotherExportsFileAtTheSamePath() throws {
        let vault = scratch.appendingPathComponent("vault")
        let dest = destinations(beside: false, folder: vault, easy: true)
        let a = try bundle(keyHex: String(repeating: "a1", count: 16)).validated()
        let b = try bundle(keyHex: String(repeating: "b2", count: 16)).validated()
        let (_, undoA) = try a.secureUndoably(besides: packageURL, destinations: dest)
        let (_, undoB) = try b.secureUndoably(besides: packageURL, destinations: dest)
        let native = vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))
        let easy = vault.appendingPathComponent(DCPKeyBundle.easyDCPDigestFilename(for: packageName))
        let bNative = try Data(contentsOf: native), bEasy = try Data(contentsOf: easy)
        XCTAssertEqual(names(in: vault).count, 4, "B's two files, A's two moved aside")

        XCTAssertEqual(undoA.rollBack(), [])
        XCTAssertEqual(try Data(contentsOf: native), bNative, "B's file survives byte for byte")
        XCTAssertEqual(try Data(contentsOf: easy), bEasy)
        XCTAssertEqual(names(in: vault), [easy.lastPathComponent, native.lastPathComponent],
                       "A's copies, moved aside by B, are gone")

        // B fails too: its own files go; A's are not resurrected.
        XCTAssertEqual(undoB.rollBack(), [])
        XCTAssertEqual(names(in: vault), [])
    }

    /// The same keys under another CPL: what an encrypted VF that generates
    /// no key of its own carries. Its file is another export's.
    private func twin(of b: DCPKeyBundle) -> DCPKeyBundle {
        var t = b
        t.keys = b.keys.map { key in
            var k = key
            k.cplID = "urn:uuid:" + UUID().uuidString.lowercased()
            return k
        }
        return t
    }

    /// Three exports holding the same inherited keys under different CPLs.
    /// E's file was there; A moved it aside; B moved A's aside; A fails.
    /// A removes only its own file: E's and B's survive byte for byte, and
    /// the leftover is exactly E's file, which could not go back.
    func testARollbackKnowsItsFileByItsBytesNotItsKeys() throws {
        let vault = scratch.appendingPathComponent("vault")
        let dest = destinations(beside: false, folder: vault)
        let e = try bundle().validated()
        let a = twin(of: e), b = twin(of: e)
        let path = vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))
        _ = try e.secureUndoably(besides: packageURL, destinations: dest)
        let eBytes = try Data(contentsOf: path)
        let (_, undoA) = try a.secureUndoably(besides: packageURL, destinations: dest)
        let eAside = try XCTUnwrap(undoA.movedAside.first).aside
        _ = try b.secureUndoably(besides: packageURL, destinations: dest)
        let bBytes = try Data(contentsOf: path)
        XCTAssertEqual(names(in: vault).count, 3)

        XCTAssertEqual(undoA.rollBack(), [.init(url: eAside, kind: .notRestored(original: path))])
        XCTAssertEqual(try Data(contentsOf: path), bBytes, "B's file survives byte for byte")
        XCTAssertEqual(try Data(contentsOf: eAside), eBytes, "E's file survives byte for byte")
        XCTAssertEqual(names(in: vault).count, 2, "only A's own file is gone")
    }

    /// A twin replaces A's file at the conventional path — by moving it
    /// aside, or by writing over it in place (same file number, other
    /// bytes). A never removes the twin's live file.
    func testARollbackNeverRemovesATwinsFile() throws {
        let vault = scratch.appendingPathComponent("vault")
        let dest = destinations(beside: false, folder: vault)
        let a = try bundle().validated()
        let path = vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))

        // Moved aside by the twin's export.
        let (_, undoA) = try a.secureUndoably(besides: packageURL, destinations: dest)
        _ = try twin(of: a).secureUndoably(besides: packageURL, destinations: dest)
        let twinBytes = try Data(contentsOf: path)
        XCTAssertEqual(undoA.rollBack(), [])
        XCTAssertEqual(try Data(contentsOf: path), twinBytes)
        XCTAssertEqual(names(in: vault), [path.lastPathComponent])

        // Written over in place by something else.
        try fm.removeItem(at: vault)
        let (_, undoA2) = try a.secureUndoably(besides: packageURL, destinations: dest)
        let inPlace = Data(twin(of: a).dcpDigXML().utf8)
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: inPlace)
        try handle.close()
        XCTAssertEqual(undoA2.rollBack(), [.init(url: path, kind: .replaced)])
        XCTAssertEqual(try Data(contentsOf: path), inPlace, "the twin's file is left as it is")
    }

    /// A file already holding these keys and more was overwritten in place,
    /// which no rollback could undo. It is moved aside now, and comes back.
    func testAFileIsNeverOverwrittenInPlace() throws {
        let b = try bundle().validated()
        var both = b
        both.keys += bundle(keyHex: String(repeating: "d4", count: 16)).keys
        let before = Data(both.dcpDigXML().utf8)
        try before.write(to: besideFile)
        let (_, undo) = try b.secureUndoably(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        try assertHoldsTheKeys(besideFile, of: b)
        XCTAssertNotEqual(try Data(contentsOf: besideFile), before)
        XCTAssertEqual(names(in: outDir).filter { $0.hasSuffix(".dcpdig") }.count, 2)
        XCTAssertEqual(undo.rollBack(), [])
        XCTAssertEqual(try Data(contentsOf: besideFile), before, "the file that was there is back")
        XCTAssertEqual(names(in: outDir).filter { $0.hasSuffix(".dcpdig") }, [besideFile.lastPathComponent])
    }

    /// A byte-identical file is left as it is, and is not this call's to undo.
    func testAByteIdenticalFileIsLeftAndKept() throws {
        let b = try bundle().validated()
        let same = Data(b.dcpDigXML().utf8)
        try same.write(to: besideFile)
        let inode = DCPKeyBundle.KeyFileUndo.fileNumber(besideFile)
        let (report, undo) = try b.secureUndoably(besides: packageURL,
                                                  destinations: destinations(beside: true, folder: nil))
        XCTAssertEqual(report.savedTo, [.besidePackage, .keystore])
        XCTAssertTrue(undo.created.isEmpty)
        XCTAssertEqual(DCPKeyBundle.KeyFileUndo.fileNumber(besideFile), inode, "not rewritten")
        XCTAssertEqual(undo.rollBack(), [])
        XCTAssertEqual(try Data(contentsOf: besideFile), same)
    }

    /// A delete that fails is returned, by path; so is a moved-aside file
    /// whose place was taken.
    func testARollbackReturnsWhatItCouldNotUndo() throws {
        let vault = scratch.appendingPathComponent("vault")
        let b = try bundle().validated()
        let (_, undo) = try b.secureUndoably(besides: packageURL, destinations: destinations(beside: false, folder: vault))
        let file = vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))
        try makeReadOnly(vault)
        XCTAssertEqual(undo.rollBack(), [.init(url: file, kind: .notRemoved)])
        XCTAssertTrue(exists(file))

        // Another title's file moved aside; its place taken before the undo.
        let other = try bundle(keyHex: String(repeating: "c3", count: 16)).validated()
        let previous = Data(other.dcpDigXML().utf8)
        try previous.write(to: besideFile)
        let (_, undo2) = try b.secureUndoably(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        let aside = try XCTUnwrap(undo2.movedAside.first).aside
        try fm.removeItem(at: besideFile)
        try Data("someone else".utf8).write(to: besideFile)
        XCTAssertEqual(undo2.rollBack(), [.init(url: besideFile, kind: .replaced),
                                          .init(url: aside, kind: .notRestored(original: besideFile))])
        XCTAssertEqual(try Data(contentsOf: besideFile), Data("someone else".utf8), "never overwritten")
        XCTAssertEqual(try Data(contentsOf: aside), previous, "kept under its new name")
    }

    /// The report a caller gets is a description: written, failures, savedTo.
    /// (The undo is `package`; `rollBack` cannot be reached from it, nor from
    /// `DCPPackageWriter.Result`, whose `keyFileReport` is a `let`.)
    func testTheReportHoldsNoUndo() throws {
        let report = try bundle().secure(besides: packageURL, destinations: destinations(beside: true, folder: nil))
        XCTAssertEqual(Mirror(reflecting: report).children.compactMap(\.label),
                       ["written", "failures", "savedTo"])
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
    private func request(beside: Bool, folder: URL?,
                         source: DCPComposition? = nil) -> DCPPackageWriter.Request {
        var r = DCPPackageWriter.Request(
            packageName: packageName, contentKind: "test", standard: .smpte,
            sourceComposition: source, mediaMode: .reference,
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

    func testWriterReportsWhereTheKeysWent() throws {
        let result = try DCPPackageWriter.write(request(beside: false, folder: unreachable),
                                                into: try writerOutDir())
        let report = try XCTUnwrap(result.keyFileReport)
        XCTAssertEqual(report.savedTo, [.keystore])
        XCTAssertEqual(report.failures.map(\.destination), [.folder(unreachable)])
        XCTAssertFalse(exists(besideFile))
        XCTAssertTrue(result.warnings.contains { $0.contains(unreachable.path) }, "\(result.warnings)")
        let stored = try DCPKeyBundle.loadAny(from: try XCTUnwrap(storeFiles.first))
        XCTAssertEqual(Set(stored.keys.map(\.keyID)).count, result.contentKeys.count)
    }

    /// Nothing can take the keys: refused before any essence, nothing left.
    func testWriterRefusesBeforeAnyEssence() throws {
        makeStoreUnreachable()
        let out = try writerOutDir()
        XCTAssertThrowsError(try DCPPackageWriter.write(request(beside: false, folder: unreachable), into: out)) {
            assertNotSaved($0, left: .nothing)
        }
        XCTAssertEqual(names(in: out), [], "no package folder, no key file")
    }

    /// A loaded OV key that is not a key: refused before anything is written,
    /// and the message carries no key material.
    func testWriterRefusesAMalformedInheritedKeyFirst() throws {
        var picture = DCPAssetRef(kind: .picture, editRateNum: 24, intrinsicDuration: 48, duration: 48)
        picture.frameRateRaw = "24 1"
        picture.aspectRaw = "2048 858"
        let keyID = UUID()
        picture.keyID = keyID
        var ov = DCPComposition(standard: .smpte, title: "ExampleFilm_OV", editRateNum: 24, editRateDen: 1)
        ov.reels = [DCPReel(picture: picture, sound: nil)]
        var r = request(beside: true, folder: nil, source: ov)
        let malformed = "0123456789abcdef0123456789abcde"   // 31 digits
        r.sourceContentKeys = [keyID: malformed]
        let out = try writerOutDir()
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) { error in
            guard case DCPPackageWriter.WriteError.sourceKeyMalformed(let reel, let kind) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(reel, 1)
            XCTAssertEqual(kind, "picture")
            XCTAssertFalse(error.localizedDescription.contains(malformed))
        }
        XCTAssertEqual(names(in: out), [])
    }

    /// The check passed, then the keys could not be written after all: the
    /// export stops before the CPL, PKL and ASSETMAP.
    func testWriterFailsBeforeTheCPLWhenTheKeysCanBeSavedNowhere() throws {
        makeStoreUnreachable()
        var r = request(beside: true, folder: nil)
        let out = try writerOutDir()
        // Once the package folder exists (after the check), take away the
        // right to create anything beside it.
        let lock = DirectoryLock(directory: outDir)
        r.isCancelled = { lock.lockIfReady(); return false }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) {
            // Its parent is read-only, so even the empty package folder
            // cannot be removed: the error names it.
            assertNotSaved($0, left: .unfinishedPackage(packageURL.standardizedFileURL))
        }
        XCTAssertTrue(lock.locked)
        XCTAssertEqual(names(in: out), [packageName], "no key copy beside the package")
        XCTAssertEqual(names(in: packageURL), [], "no CPL, PKL, ASSETMAP or VOLINDEX")
    }

    /// The same with essence already in the package folder: it is named.
    func testWriterNamesTheUnfinishedPackageItLeaves() throws {
        makeStoreUnreachable()
        // Essence already there (as a rewrap would have written it).
        try Data("essence".utf8).write(to: packageURL.appendingPathComponent("picture.mxf"))
        var r = request(beside: true, folder: nil)
        let lock = DirectoryLock(directory: outDir)
        r.isCancelled = { lock.lockIfReady(); return false }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: outDir)) { error in
            guard case DCPKeyBundle.KeyFileError.notSaved(_, .unfinishedPackage(let url)) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(url.standardizedFileURL.path, self.packageURL.standardizedFileURL.path)
            XCTAssertTrue(error.localizedDescription.contains(self.packageURL.lastPathComponent))
        }
        let left = names(in: packageURL)
        XCTAssertEqual(left, ["picture.mxf"], "no CPL, PKL, ASSETMAP or VOLINDEX")
        XCTAssertFalse(exists(besideFile))
    }

    /// Cancelled after the keys were secured: this export's key files go,
    /// a file that was there before comes back, the store entry stays.
    func testACancelAfterTheKeysUndoesThisExportsKeyFiles() throws {
        // A key file of another title already sits where ours goes.
        let other = try bundle(keyHex: String(repeating: "c3", count: 16)).validated()
        let previous = Data(other.dcpDigXML().utf8)
        let out = try writerOutDir()
        try previous.write(to: besideFile)
        var r = request(beside: true, folder: nil)
        let cancel = CancelAfterKeys(watch: outDir, previous: previous, file: besideFile)
        r.isCancelled = { cancel.shouldCancel() }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        XCTAssertTrue(cancel.cancelled)
        XCTAssertEqual(try Data(contentsOf: besideFile), previous, "the file that was there is back")
        XCTAssertEqual(names(in: outDir).filter { $0.hasSuffix(".dcpdig") }, [besideFile.lastPathComponent],
                       "no copy of this export's keys left beside the package")
        XCTAssertEqual(storeFiles.count, 1, "the store entry stays")
    }

    /// Every copy — beside the package and in the key folder, ours and the
    /// easyDCP one — is undone by a cancel after the keys.
    func testACancelUndoesTheKeyFolderAndEasyDCPCopies() throws {
        let vault = scratch.appendingPathComponent("vault")
        var r = request(beside: true, folder: vault)
        r.keyDestinations.alsoEasyDCPCompatible = true
        let out = try writerOutDir()
        let afterKeys = AfterKeys(file: vault.appendingPathComponent(DCPKeyBundle.easyDCPDigestFilename(for: packageName)))
        r.isCancelled = { afterKeys.fire() }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        XCTAssertTrue(afterKeys.fired)
        XCTAssertEqual(names(in: vault), [])
        XCTAssertEqual(names(in: outDir).filter { $0.hasSuffix(".dcpdig") }, [])
        XCTAssertEqual(storeFiles.count, 1, "the store entry stays")
        XCTAssertFalse(exists(packageURL.appendingPathComponent("ASSETMAP.xml")))
    }

    /// A failure (not a cancel) at each stage after the keys: writing the
    /// package's documents, the VOLINDEX, the ASSETMAP. Each throws its own
    /// error, leaves no ASSETMAP file, and takes this export's key file away.
    func testAFailureAfterTheKeysAtEachStageRollsThemBack() throws {
        enum Stage: CaseIterable { case documents, volIndex, assetMap }
        for stage in Stage.allCases {
            var r = request(beside: true, folder: nil)
            if fm.fileExists(atPath: packageURL.path) {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: packageURL.path)
                try fm.removeItem(at: packageURL)
            }
            try fm.createDirectory(at: packageURL, withIntermediateDirectories: true)
            let afterKeys = AfterKeys(file: besideFile, cancels: false)
            switch stage {
            case .documents:
                // The package folder turns read-only once the keys are out.
                let folder = packageURL!
                afterKeys.action = {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
                }
                readOnly.append(folder)
            case .volIndex:
                try fm.createDirectory(at: packageURL.appendingPathComponent("VOLINDEX.xml"),
                                       withIntermediateDirectories: false)
            case .assetMap:
                try fm.createDirectory(at: packageURL.appendingPathComponent("ASSETMAP.xml"),
                                       withIntermediateDirectories: false)
            }
            r.isCancelled = { afterKeys.fire() }
            XCTAssertThrowsError(try DCPPackageWriter.write(r, into: outDir), "\(stage)") { error in
                XCTAssertFalse(error is CancellationError, "\(stage)")
                XCTAssertFalse(error is DCPKeyBundle.KeyFileError, "\(stage): \(error)")
            }
            XCTAssertTrue(afterKeys.fired, "\(stage)")
            var isDirectory: ObjCBool = false
            let assetMap = fm.fileExists(atPath: packageURL.appendingPathComponent("ASSETMAP.xml").path,
                                         isDirectory: &isDirectory)
            XCTAssertTrue(!assetMap || isDirectory.boolValue, "\(stage): no ASSETMAP file")
            XCTAssertFalse(exists(besideFile), "\(stage): the key file is rolled back")
        }
    }

    /// The undo is incomplete: the error says what was left, by path, and
    /// still carries the failure that caused it — never a key.
    func testAnIncompleteUndoIsInTheError() throws {
        let vault = scratch.appendingPathComponent("vault")
        var r = request(beside: false, folder: vault)
        try fm.createDirectory(at: packageURL.appendingPathComponent("VOLINDEX.xml"), withIntermediateDirectories: true)
        let file = vault.appendingPathComponent(DCPKeyBundle.digestFilename(for: packageName))
        let afterKeys = AfterKeys(file: file, cancels: false)
        afterKeys.action = {
            try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: vault.path)
        }
        readOnly.append(vault)
        r.isCancelled = { afterKeys.fire() }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: outDir)) { error in
            guard case DCPKeyBundle.KeyFileError.undoIncomplete(let underlying, let leftovers) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertFalse(underlying is DCPKeyBundle.KeyFileError)
            XCTAssertEqual(leftovers, [.init(url: file, kind: .notRemoved)])
            XCTAssertTrue(error.localizedDescription.contains(file.path), error.localizedDescription)
            self.assertNoKeyMaterial(error)
        }
        XCTAssertTrue(exists(file))
    }

    /// A destination that failed the check but took the keys when they were
    /// written: the callback heard about the check, the warnings say what
    /// happened — saved, so no "could not be saved".
    func testTheWarningsSayWhatHappenedWhenTheKeysWereWritten() throws {
        let out = try writerOutDir()
        let locked = scratch.appendingPathComponent("locked")
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        let vault = locked.appendingPathComponent("vault")
        try makeReadOnly(locked)
        var r = request(beside: false, folder: vault)
        let seen = Box<[DCPKeyBundle.KeyFileDestination]>([])
        r.keyDestinationProblems = { failures in
            seen.value = failures.map(\.destination)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        let result = try DCPPackageWriter.write(r, into: out)
        XCTAssertEqual(seen.value, [.folder(vault)])
        XCTAssertEqual(result.keyFileReport?.savedTo, [.folder(vault), .keystore])
        XCTAssertTrue(result.keyFileReport?.failures.isEmpty ?? false)
        XCTAssertFalse(result.warnings.contains { $0.contains(vault.path) }, "\(result.warnings)")
    }

    /// A destination that fails the check while another passes is told to
    /// the caller before any essence, and the operator can stop there.
    func testThePreflightsPartialFailuresReachTheCallerBeforeEncoding() throws {
        let out = try writerOutDir()
        let seen = Box<[DCPKeyBundle.KeyFileDestination]>([])
        let packageURL = self.packageURL!
        var r = request(beside: false, folder: unreachable)
        r.keyDestinationProblems = { failures in
            seen.value = failures.map(\.destination)
            let inPackage = (try? FileManager.default.contentsOfDirectory(atPath: packageURL.path)) ?? []
            XCTAssertEqual(inPackage, [], "told before anything is written")
        }
        let result = try DCPPackageWriter.write(r, into: out)
        XCTAssertEqual(seen.value, [.folder(unreachable)])
        XCTAssertEqual(result.warnings.filter { $0.contains(unreachable.path) }.count, 1, "\(result.warnings)")

        // The operator stops on it: nothing is written.
        try fm.removeItem(at: packageURL)
        let stop = Box(false)
        r.keyDestinationProblems = { _ in stop.value = true }
        r.isCancelled = { stop.value }
        XCTAssertThrowsError(try DCPPackageWriter.write(r, into: out)) {
            XCTAssertTrue($0 is CancellationError, "\($0)")
        }
        XCTAssertEqual(names(in: out), [], "no package folder, no key file")
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Once `file` exists (the keys are secured), runs `action` and, when
/// `cancels`, answers every later poll with a cancel.
private final class AfterKeys: @unchecked Sendable {
    let file: URL
    let cancels: Bool
    var action: () -> Void = {}
    private(set) var fired = false
    init(file: URL, cancels: Bool = true) { self.file = file; self.cancels = cancels }
    func fire() -> Bool {
        if !fired, FileManager.default.fileExists(atPath: file.path) {
            fired = true
            action()
        }
        return fired && cancels
    }
}

/// Makes `directory` read-only the second time the writer polls for a
/// cancel: the first poll is on entry, the second after the package folder
/// exists and the destinations were checked.
private final class DirectoryLock: @unchecked Sendable {
    let directory: URL
    private var calls = 0
    private(set) var locked = false
    init(directory: URL) { self.directory = directory }
    func lockIfReady() {
        calls += 1
        guard !locked, calls == 2 else { return }
        locked = true
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
    }
}

/// Cancels the export the first time it is asked after this export's key
/// file has replaced `previous` beside the package.
private final class CancelAfterKeys: @unchecked Sendable {
    let watch: URL
    let previous: Data
    let file: URL
    private(set) var cancelled = false
    init(watch: URL, previous: Data, file: URL) { self.watch = watch; self.previous = previous; self.file = file }
    func shouldCancel() -> Bool {
        if cancelled { return true }
        if let now = try? Data(contentsOf: file), now != previous { cancelled = true }
        return cancelled
    }
}
