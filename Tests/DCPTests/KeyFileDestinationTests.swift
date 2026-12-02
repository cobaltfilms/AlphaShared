import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead

// MARK: - Where an encrypted export leaves its keys
//
// A key file beside the package travels with the package. That is right when
// handing over a package someone must unlock and wrong when it is not, so the
// destination became a choice — with one thing deliberately not negotiable: the
// keystore copy, which is what makes a lost key file survivable.

final class KeyFileDestinationTests: XCTestCase {

    private var scratch: URL!
    private var packageURL: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-keys-\(UUID().uuidString)")
        packageURL = scratch.appendingPathComponent("FILM_FTR_S_EN-XX_2K_SMPTE_OV")
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        // The durable keystore copy goes to a keystore inside the scratch
        // folder, never the operator's Application Support.
        DCPKeyBundle.keystoreDirectoryOverride = scratch.appendingPathComponent("DCPKeys")
    }

    override func tearDownWithError() throws {
        // Every write also lands a copy in the keystore (redirected into the
        // scratch folder above); sweep it regardless, so no run can add a fake
        // package to the key lists both apps show.
        for url in DCPKeyBundle.storedFiles(forPackage: packageURL.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        DCPKeyBundle.keystoreDirectoryOverride = nil
        try? FileManager.default.removeItem(at: scratch)
    }

    private func bundle() -> DCPKeyBundle {
        DCPKeyBundle(packageName: packageURL.lastPathComponent,
                     contentTitle: "Film",
                     createdISO8601: "2026-08-27T10:00:00+00:00",
                     keys: [DCPKeyBundle.Key(keyType: "MDIK",
                                             keyID: UUID(),
                                             keyHex: String(repeating: "ab", count: 16),
                                             cplID: UUID(),
                                             assetID: UUID(),
                                             reelID: UUID(),
                                             annotationText: "picture",
                                             cplName: "FILM")],
                     isInterop: false)
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    func testTheDefaultWritesBesideThePackage() throws {
        _ = try bundle().write(besides: packageURL)
        XCTAssertTrue(names(in: scratch).contains("\(packageURL.lastPathComponent).dcpdig"))
    }

    func testAFolderDestinationGetsItsOwnCopy() throws {
        let vault = scratch.appendingPathComponent("vault")
        _ = try bundle().write(besides: packageURL,
                               destinations: .init(besidePackage: false, folder: vault))
        XCTAssertTrue(names(in: vault).contains("\(packageURL.lastPathComponent).dcpdig"),
                      "the vault folder is created and written into")
        XCTAssertFalse(names(in: scratch).contains("\(packageURL.lastPathComponent).dcpdig"),
                       "unticking 'beside the package' has to mean it")
    }

    func testBothDestinationsAtOnce() throws {
        let vault = scratch.appendingPathComponent("vault")
        _ = try bundle().write(besides: packageURL,
                               destinations: .init(besidePackage: true, folder: vault))
        XCTAssertTrue(names(in: scratch).contains("\(packageURL.lastPathComponent).dcpdig"))
        XCTAssertTrue(names(in: vault).contains("\(packageURL.lastPathComponent).dcpdig"))
    }

    /// The easyDCP copy asserts Fraunhofer's namespace, so it must never share a
    /// filename with ours — handing a lab the wrong one is silent.
    func testTheEasyDCPCopySitsBesideEachOtherCopyUnderItsOwnName() throws {
        let vault = scratch.appendingPathComponent("vault")
        let written = try bundle().write(
            besides: packageURL,
            destinations: .init(besidePackage: true, folder: vault,
                                alsoEasyDCPCompatible: true))

        let easyName = "\(packageURL.lastPathComponent)-easyDCP.dcpdig"
        XCTAssertTrue(names(in: scratch).contains(easyName))
        XCTAssertTrue(names(in: vault).contains(easyName))
        XCTAssertNotEqual(easyName, "\(packageURL.lastPathComponent).dcpdig")

        let easy = try XCTUnwrap(written.first { $0.lastPathComponent == easyName })
        let xml = try String(contentsOf: easy, encoding: .utf8)
        XCTAssertTrue(xml.contains("FHG_DCP_DIGEST"), "the easyDCP copy is in Fraunhofer's shape")

        let native = try XCTUnwrap(written.first {
            $0.lastPathComponent == "\(packageURL.lastPathComponent).dcpdig"
        })
        let nativeXML = try String(contentsOf: native, encoding: .utf8)
        XCTAssertTrue(nativeXML.contains("DCPKeyDigest"), "ours stays in our own namespace")
    }

    /// Not a setting: it is what makes a lost key file survivable.
    func testTheKeystoreCopyIsWrittenEvenWithEveryDestinationOff() throws {
        let written = try bundle().write(besides: packageURL,
                                         destinations: .init(besidePackage: false, folder: nil))
        XCTAssertTrue(written.contains { $0.path.contains(DCPKeyBundle.keystoreDirectory.lastPathComponent) },
                      "an operator choosing where the delivery copy goes is not asking to have none")
    }
}
