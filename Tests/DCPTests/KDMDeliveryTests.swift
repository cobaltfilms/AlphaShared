import XCTest
import AlphaSubCore
@testable import AlphaSubDCPWrite

// MARK: - The covering email
//
// A KDM carries its own signer chain and a conformant server anchors no trust
// to it, so a delivery is the keys and a note saying what they are. What is
// tested here is that the note is right: the recipient's language, an
// unambiguous validity window, one email per cinema, and — the regression that
// motivated the rewrite — not one word asking a booth to install a certificate.

final class KDMDeliveryTests: XCTestCase {

    private func context(_ language: KDMDelivery.Language = .en) -> KDMDelivery.Context {
        KDMDelivery.Context(
            contentTitle: "SampleFilm_FTR-1_F-166_FR-XX_FR_51_2K_CBT_20260828_CBT_SMPTE_OV",
            screenLabel: "Cinema A — Salle 3",
            kdmFilenames: ["KDM_SampleFilm@Barco-ICMP.0000000001_cert.pem.kdm.xml"],
            compositionIDs: ["urn:uuid:6f9619ff-8b86-d011-b42d-00c04fc964ff"],
            notBefore: Date(timeIntervalSince1970: 1_788_000_000),
            notAfter: Date(timeIntervalSince1970: 1_789_000_000),
            language: language,
            senderName: "Delivery Desk — DEMO")
    }

    // MARK: What the email says

    /// The facts a booth files the delivery by, and the two things they do.
    func testTheEmailStatesTheKeysTheWindowAndTheServer() {
        let draft = KDMDelivery.draft(context())
        XCTAssertTrue(draft.subject.contains("Cinema A — Salle 3"), draft.subject)
        let body = draft.body
        XCTAssertTrue(body.contains("KDM_SampleFilm@Barco-ICMP.0000000001_cert.pem.kdm.xml"))
        XCTAssertTrue(body.contains("urn:uuid:6f9619ff-8b86-d011-b42d-00c04fc964ff"))
        XCTAssertTrue(body.contains("Target server: Cinema A — Salle 3"), body)
        XCTAssertTrue(body.contains("1. Ingest the KDM"), body)
        XCTAssertTrue(body.contains("2. Check that the matching composition"), body)
        XCTAssertTrue(body.contains("Delivery Desk — DEMO"))
    }

    /// The regression this suite exists for. ST 430-1 §5.1 designs the KDM so a
    /// recipient needs no store of root certificates, and ISDCF Doc 5 Annex A
    /// marks the trusted-root rule N/A for the signing chain. Asking a cinema
    /// to import a CA is both unnecessary and something most circuits refuse on
    /// policy — it must not creep back into the email in any language.
    func testNoLanguageAsksTheCinemaToInstallAnything() {
        let forbidden = ["root", "racine", "wurzel", "raíz", "radice", "raiz",
                         "certificat", "certificate", "certificado", "certificaat",
                         "zertifikat", "certificato", "import", "importe",
                         "importieren", "importar", "importeer", "vertrauen",
                         "trust", "confiance", "confianza", "attendibile"]
        for language in KDMDelivery.Language.allCases {
            let body = KDMDelivery.draft(context(language)).body.lowercased()
            for word in forbidden {
                XCTAssertFalse(body.contains(word), "\(language) email mentions “\(word)”")
            }
        }
    }

    /// A table of closures is easy to fill in by copying English and forgetting
    /// to translate. Comparing whole bodies catches that.
    func testNoLanguageIsSilentlyStillEnglish() {
        let english = KDMDelivery.draft(context(.en)).body
        for language in KDMDelivery.Language.allCases where language != .en {
            XCTAssertNotEqual(KDMDelivery.draft(context(language)).body, english,
                              "\(language) is still the English text")
        }
    }

    /// French sets a space before a colon; the others do not. A cinema in
    /// Lyon reading "Fichier KDM:" has been sent something sloppy by a tool
    /// that claims to write their language.
    func testFrenchPunctuatesItsLabelsTheFrenchWay() {
        let french = KDMDelivery.draft(context(.fr)).body
        XCTAssertTrue(french.contains("Fichier KDM\u{00A0}: "), french)
        XCTAssertFalse(french.contains("Fichier KDM: "))
        for language in KDMDelivery.Language.allCases where language != .fr {
            let body = KDMDelivery.draft(context(language)).body
            XCTAssertFalse(body.contains("\u{00A0}: "), "\(language) should not space its colons")
        }
    }

    // MARK: Dates

    /// "12/09/2026" is two different days depending on who reads it, and a
    /// validity window is the one field in this email that must not be
    /// ambiguous. ISO order, plus the offset spelled out.
    func testTheValidityWindowIsUnambiguous() {
        let zone = TimeZone(secondsFromGMT: 2 * 3600)!
        let stamp = KDMDelivery.timestamp(Date(timeIntervalSince1970: 1_788_000_000),
                                          timeZone: zone)
        XCTAssertTrue(stamp.hasSuffix("(UTC+02:00)"), stamp)
        XCTAssertTrue(stamp.hasPrefix("2026-"), stamp)
        let west = KDMDelivery.timestamp(Date(timeIntervalSince1970: 1_788_000_000),
                                         timeZone: TimeZone(secondsFromGMT: -5 * 3600)!)
        XCTAssertTrue(west.hasSuffix("(UTC-05:00)"), west)
    }

    // MARK: Grouping a run into deliveries

    /// One email per cinema folder — not one per KDM, and not one for the whole
    /// run. The output mirrors the CERTS folder the cinema sent, and that
    /// structure is the addressing.
    func testABatchGroupsByTheFolderTheCinemaSent() {
        let out = URL(fileURLWithPath: "/tmp/out")
        let cinemaA = target(folder: "Cinema_A_Salle_3", file: "barco_cert.pem")
        let cinemaB = target(folder: "Cinema_B_Salle_1", file: "dolby_cert.pem")
        let outcomes = [
            DCPKDMGenerator.BatchOutcome(
                target: cinemaA,
                written: [out.appendingPathComponent("Cinema_A_Salle_3/KDM_a.kdm.xml"),
                          out.appendingPathComponent("Cinema_A_Salle_3/KDM_b.kdm.xml")],
                failure: nil),
            DCPKDMGenerator.BatchOutcome(
                target: cinemaB,
                written: [out.appendingPathComponent("Cinema_B_Salle_1/KDM_a.kdm.xml")],
                failure: nil),
        ]
        let groups = KDMDeliveryKit.groups(from: outcomes)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].label, "Cinema_A_Salle_3")
        XCTAssertEqual(groups[0].kdms.count, 2)
        XCTAssertEqual(groups[1].label, "Cinema_B_Salle_1")
    }

    /// A recipient that produced nothing must not appear as a delivery: an
    /// email promising an attachment that was never written is worse than the
    /// error already in the log.
    func testAFailedRecipientIsNotADelivery() {
        let outcomes = [
            DCPKDMGenerator.BatchOutcome(target: target(folder: "Cinema_A", file: "a.pem"),
                                         written: [], failure: "unreadable certificate"),
        ]
        XCTAssertTrue(KDMDeliveryKit.groups(from: outcomes).isEmpty)
    }

    /// Certificates picked as loose files have no folder, so the screen falls
    /// back to the certificate's own name — never the normalised temporary
    /// copy, which is a UUID and tells a projectionist nothing.
    func testALooseCertificateIsNamedAfterItself() {
        let t = DCPKDMTargets.Target(
            sourceFile: URL(fileURLWithPath: "/certs/Barco-ICMP.0000000001_cert.pem"),
            certificate: URL(fileURLWithPath: "/tmp/kdm-recipient-9F2C.pem"),
            sourceFolder: nil)
        XCTAssertEqual(KDMDeliveryKit.screenName(for: t), "Barco-ICMP.0000000001_cert")
    }

    /// The recipient language is picked per delivery and must never silently
    /// become the operator's own interface language.
    func testAnUnknownLanguageFallsBackToEnglishNotToTheOperator() {
        XCTAssertEqual(KDMDelivery.Language.matching("pt-BR"), .pt)
        XCTAssertEqual(KDMDelivery.Language.matching("fr_FR"), .fr)
        XCTAssertEqual(KDMDelivery.Language.matching("ja"), .en)
    }

    private func target(folder: String, file: String) -> DCPKDMTargets.Target {
        DCPKDMTargets.Target(
            sourceFile: URL(fileURLWithPath: "/certs/\(folder)/\(file)"),
            certificate: URL(fileURLWithPath: "/tmp/normalised-\(file)"),
            sourceFolder: URL(fileURLWithPath: "/certs/\(folder)"))
    }
}
