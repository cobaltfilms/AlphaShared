import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite

// MARK: - Issuing for a cinema's CERTS folder
//
// A cinema sends a folder per screen, each holding the device certificate, its
// chain, and the CA and root above it:
//
//   0000000001_BARCO DP4K-23BLP_SALLE 1/
//     Barco-ICMP.0000000001_cert.pem     ← the projector
//     Barco-ICMP.0000000001_chain.pem    ← the same projector, plus its chain
//     Barco-ICMP-CA.01._cert.pem         ← a certificate authority
//     Barco-ICMP-ROOT_cert.pem           ← the root
//
// easyDCP, run recursively over that, writes four KDMs — one per file, three of
// which unlock nothing. What matters is that a KDM reaches the projector, and
// that its NAME says which screen it is for: a projectionist holding twelve
// files called <film>_KDM_<8 hex>.xml cannot tell them apart.

final class KDMTargetNamingTests: XCTestCase {

    /// A cinema's own CERTS delivery: `ALPHASUB_TEST_CERTS` points at it. No
    /// default path — it lived on a project volume, under the film's name, and
    /// a film is never named here. Without the variable the tests that read
    /// the folder skip and say so.
    private var certsRoot: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["ALPHASUB_TEST_CERTS"]
            ?? "/nonexistent/ALPHASUB_TEST_CERTS-not-set")
    }

    private func target(file: String, folder: String?) -> DCPKDMTargets.Target {
        DCPKDMTargets.Target(
            sourceFile: URL(fileURLWithPath: "/certs/\(folder ?? "")/\(file)"),
            certificate: URL(fileURLWithPath: "/tmp/kdm-recipient-ABC.pem"),
            sourceFolder: folder.map { URL(fileURLWithPath: "/certs/\($0)") })
    }

    /// The shape easyDCP writes, because a cinema's filing already expects it.
    func testTheKDMIsNamedForTheScreenAndFoldersByCinema() {
        let t = target(file: "Barco-ICMP.0000000001_cert.pem",
                       folder: "0000000001_BARCO DP4K-23BLP_SALLE 1")
        let url = DCPKDMTargets.outputURL(
            for: t,
            contentTitle: "SampleFilm_FTR_F-166_FR-XX_FR_51_2K_CIN_20260827_CBT_SMPTE_OV",
            in: URL(fileURLWithPath: "/out"))

        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent,
                       "SampleFilm_FTR_F-166_FR-XX_FR_51_2K_CIN_20260827_CBT_SMPTE_OV"
                       + "_0000000001_BARCO DP4K-23BLP_SALLE 1",
                       "one subfolder per screen, the film in front of the cinema's own name")
        XCTAssertEqual(url.lastPathComponent,
                       "KDM_SampleFilm_FTR_F-166_FR-XX_FR_51_2K_CIN_20260827_CBT_SMPTE_OV@Barco-ICMP.0000000001_cert.pem.kdm.xml")
    }


    /// The same cinema receives keys for every picture a facility delivers. If
    /// the folder carried only the screen's name, the second film issued into
    /// the same output directory would overwrite the first — silently, because
    /// the KDMs inside are the only thing that differs.
    func testTwoFilmsForOneScreenDoNotShareAFolder() {
        let t = target(file: "Barco.pem", folder: "SALLE 1")
        let first = DCPKDMTargets.outputURL(for: t, contentTitle: "SampleFilm_FTR",
                                            in: URL(fileURLWithPath: "/out"))
        let second = DCPKDMTargets.outputURL(for: t, contentTitle: "AutreFilm_FTR",
                                             in: URL(fileURLWithPath: "/out"))
        XCTAssertNotEqual(first.deletingLastPathComponent(),
                          second.deletingLastPathComponent())
        // The cinema's own word for the screen survives, at the end where a
        // projectionist scanning a column of folders will still find it.
        XCTAssertTrue(first.deletingLastPathComponent().lastPathComponent.hasSuffix("SALLE 1"))
    }

    /// The name has to come from the file the CINEMA sent. The resolver
    /// normalises certificates into a temporary file, and naming a delivery
    /// after `kdm-recipient-9F2C….pem` would tell a projectionist nothing.
    func testTheNameComesFromTheCinemasFileNotTheTemporaryCopy() {
        let t = target(file: "SALLE 4.pem", folder: "Cinema_A")
        let url = DCPKDMTargets.outputURL(for: t, contentTitle: "Film", in: URL(fileURLWithPath: "/out"))
        XCTAssertTrue(url.lastPathComponent.contains("SALLE 4.pem"))
        XCTAssertFalse(url.lastPathComponent.contains("kdm-recipient"))
    }

    /// A file picked directly has no folder to mirror, so it lands at the top.
    func testAnExplicitFileLandsInTheOutputFolderItself() {
        let t = target(file: "screen.pem", folder: nil)
        let url = DCPKDMTargets.outputURL(for: t, contentTitle: "Film", in: URL(fileURLWithPath: "/out"))
        XCTAssertEqual(url.deletingLastPathComponent().path, "/out")
    }

    /// One content title cannot tell two compositions apart.
    func testAMultiCPLPackageDistinguishesItsCPLs() {
        let t = target(file: "screen.pem", folder: "Cinema_A")
        let a = DCPKDMTargets.outputURL(for: t, contentTitle: "Film", cplSuffix: "aabbccdd",
                                        in: URL(fileURLWithPath: "/out"))
        let b = DCPKDMTargets.outputURL(for: t, contentTitle: "Film", cplSuffix: "11223344",
                                        in: URL(fileURLWithPath: "/out"))
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.lastPathComponent.contains("aabbccdd"))
    }

    func testASlashInATitleCannotBecomeAFolder() {
        let t = target(file: "screen.pem", folder: nil)
        let url = DCPKDMTargets.outputURL(for: t, contentTitle: "Film/Part 2",
                                          in: URL(fileURLWithPath: "/out"))
        XCTAssertEqual(url.deletingLastPathComponent().path, "/out")
        XCTAssertTrue(url.lastPathComponent.contains("Film-Part 2"))
    }

    // MARK: Against the real folder on this machine

    /// The whole point, measured on a cinema's actual CERTS folder: four files,
    /// one projector.
    func testARealCinemaFolderResolvesToOneProjector() throws {
        // The delivery's first Barco screen folder, named `<serial>_BARCO …`.
        let screens = (try? FileManager.default.contentsOfDirectory(
            at: certsRoot, includingPropertiesForKeys: nil)) ?? []
        guard let screen = screens.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            .first(where: { $0.lastPathComponent.uppercased().contains("_BARCO") })
        else { throw XCTSkip("set ALPHASUB_TEST_CERTS to a cinema's CERTS folder to run this") }
        let serial = String(screen.lastPathComponent.prefix { $0 != "_" })

        let resolution = DCPKDMTargets.resolve(selection: [screen], recursive: true)
        XCTAssertEqual(resolution.targets.count, 1,
                       "the CA, the root and the chain duplicate are not projectors: \(resolution.targets.map(\.label))")
        XCTAssertTrue(resolution.targets[0].sourceFile.lastPathComponent.contains(serial))

        let reasons = Set(resolution.skipped.map(\.reason))
        XCTAssertTrue(reasons.contains { $0.contains("authority") },
                      "a skipped CA has to say why: \(resolution.skipped.map { "\($0.file.lastPathComponent): \($0.reason)" })")
    }

    /// The cinema sent four screens; a recursive scan of the whole delivery
    /// finds all four and no duplicates.
    func testTheWholeCinemaDeliveryResolvesToItsScreens() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: certsRoot.path),
                          "set ALPHASUB_TEST_CERTS to a cinema's CERTS folder to run this")
        let resolution = DCPKDMTargets.resolve(selection: [certsRoot], recursive: true)
        XCTAssertEqual(resolution.targets.count, 4,
                       "four screens: \(resolution.targets.map(\.label))")
        XCTAssertEqual(Set(resolution.targets.map(\.sourceFolder?.lastPathComponent)).count, 4,
                       "each KDM lands in its own screen's folder")
    }

    /// Not recursive means not recursive: the screens are one level down.
    func testANonRecursiveScanOfTheDeliveryFindsNothing() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: certsRoot.path),
                          "set ALPHASUB_TEST_CERTS to a cinema's CERTS folder to run this")
        XCTAssertTrue(DCPKDMTargets.resolve(selection: [certsRoot], recursive: false).targets.isEmpty)
    }

    func testAMissingSelectionIsReportedRatherThanIgnored() {
        let missing = URL(fileURLWithPath: "/nowhere/at/all.pem")
        let resolution = DCPKDMTargets.resolve(selection: [missing], recursive: false)
        XCTAssertTrue(resolution.targets.isEmpty)
        XCTAssertEqual(resolution.skipped.count, 1)
    }
}
