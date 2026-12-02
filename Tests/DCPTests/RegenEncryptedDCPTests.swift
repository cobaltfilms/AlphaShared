import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// One-off regenerator: authors a fresh ENCRYPTED SMPTE OV (with the dsig-
/// prefixed signature, per-encrypted-asset Hash, and a subtitle-free XX CPL)
/// plus one KDM per CPL to the EasyDCP recipient certificate, into
/// ALPHASHARED_FIXTURES/regenerated-encrypted —
/// so the fixes can be re-checked in EasyDCP Player. Skips when the source DCP
/// or the recipient cert folder is absent.
final class RegenEncryptedDCPTests: XCTestCase {

    private let sourceOV = PrivateFixtures.fixture("short-smpte-ov")
    private let recipientCertFolder = PrivateFixtures.fixture("easydcp-player-certificate")
    private let outRoot = PrivateFixtures.fixture("regenerated-encrypted")

    func testRegenerateEncryptedDCPAndKDMs() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["REGEN_DCP"] != "1",
                      "set REGEN_DCP=1 to regenerate the test DCP in ALPHASHARED_FIXTURES")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: sourceOV.path),
                      "source OV not present")
        registerAllFormats()

        // Fresh signer chain (v2 CNs) — force regenerate to be sure.
        let signer = try DCPSigner.regenerate()

        let ov = try DCPPackageReader.read(packageURL: sourceOV).composition

        func track(_ lang: String, _ text: String) -> Track {
            var t = Track(name: lang.uppercased(), language: LanguageCode(lang))
            t.frameRate = .fps24
            t.subtitles = [
                Subtitle(startTime: Timecode.fromSeconds(10, frameRate: .fps24),
                         endTime: Timecode.fromSeconds(13, frameRate: .fps24),
                         textBlocks: [TextBlock(plainText: text)]),
            ]
            return t
        }
        func version(_ t: Track) -> DCPPackageWriter.SubtitleVersion {
            let reels = ReelMapper.splitIntoReels(
                track: t, reelDurations: ov.reels.map(\.durationEditUnits), editRate: ov.editRate)
            return DCPPackageWriter.SubtitleVersion(cplName: "AQuietSea_\(t.language.rawValue.uppercased())", reels: reels)
        }

        try? FileManager.default.removeItem(at: outRoot)
        try FileManager.default.createDirectory(at: outRoot, withIntermediateDirectories: true)

        let request = DCPPackageWriter.Request(
            packageName: "AQuietSea_ENCRYPTED_v2_SMPTE_OV",
            contentKind: "short",
            standard: .smpte,
            sourceComposition: ov,
            // Encryption requires rewrap — the media gets AES-encrypted during
            // the rewrite pass (reads every frame; minutes for a feature).
            mediaMode: .rewrap,
            versions: [
                version(track("nl", "Een stille zee")),
                version(track("fr", "Une mer tranquille")),
                DCPPackageWriter.SubtitleVersion(cplName: "AQuietSea_XX", reels: [], isSubtitleFree: true),
            ],
            fontData: nil,
            frameRate: .fps24,
            metadata: DCPPackageWriter.CompositionMetadata(
                fullContentTitle: "AQuietSea",
                versionNumber: 1,
                mainSoundConfig: "51/L,R,C,LFE,Ls,Rs",
                pictureWidth: 2048, pictureHeight: 858),
            signer: signer,
            encrypt: true)
        let result = try DCPPackageWriter.write(request, into: outRoot)
        print("ENCRYPTED DCP: \(result.packageURL.path)")

        // Also a PLAINTEXT OV so subtitles can be verified without a KDM.
        var plainReq = request
        plainReq.packageName = "AQuietSea_PLAIN_v2_SMPTE_OV"
        plainReq.encrypt = false
        plainReq.mediaMode = .copy    // plaintext media can ship bit-exact
        let plainResult = try DCPPackageWriter.write(plainReq, into: outRoot)
        print("PLAINTEXT DCP: \(plainResult.packageURL.path)")

        // Encrypted subtitle CPLs must carry KeyId + Hash.
        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        for f in files where f.hasSuffix("_CPL.xml") {
            let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(f), encoding: .utf8)
            if cpl.contains("<MainSubtitle>") {
                XCTAssertTrue(cpl.contains("<KeyId>"), "\(f): encrypted subtitle needs KeyId")
                XCTAssertTrue(cpl.contains("<Hash>"), "\(f): encrypted subtitle needs Hash")
            }
            XCTAssertTrue(cpl.contains("<dsig:X509Certificate>"), "\(f): dsig-prefixed certs")
        }

        // KDMs — one per CPL — if the recipient cert is present.
        if FileManager.default.fileExists(atPath: recipientCertFolder.path),
           let bundle = DCPKeyBundle.allStored().first(where: { $0.packageName.contains("ENCRYPTED_v2") }) {
            let recip = try DCPRecipientCertificate.resolve(from: recipientCertFolder)
            let kdmDir = outRoot.appendingPathComponent("KDMs")
            try FileManager.default.createDirectory(at: kdmDir, withIntermediateDirectories: true)
            let kdms = try DCPKDMGenerator.generate(
                bundle: bundle, recipientCertificate: recip,
                notBefore: Date(), notAfter: Date().addingTimeInterval(86_400 * 90),
                signer: signer, intoDirectory: kdmDir)
            print("KDMs (\(kdms.count)): \(kdms.map(\.lastPathComponent))")
            XCTAssertGreaterThanOrEqual(kdms.count, 2, "one KDM per encrypted CPL")
        } else {
            print("Recipient cert folder or key bundle missing — KDMs skipped")
        }
    }

    func testRegenKDMsOnly() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["REGEN_KDM"] != "1", "set REGEN_KDM=1")
        let keysURL = PrivateFixtures.fixture("regenerated-encrypted/AQuietSea_ENCRYPTED_v2_SMPTE_OV.keys.json")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: keysURL.path))
        registerAllFormats()
        let signer = try DCPSigner.shared()
        let bundle = try DCPKeyBundle.load(from: keysURL)
        let recip = try DCPRecipientCertificate.resolve(from: PrivateFixtures.fixture("easydcp-player-certificate"))
        let kdmDir = PrivateFixtures.fixture("regenerated-encrypted/KDMs")
        try? FileManager.default.removeItem(at: kdmDir)
        try FileManager.default.createDirectory(at: kdmDir, withIntermediateDirectories: true)
        let out = try DCPKDMGenerator.generate(bundle: bundle, recipientCertificate: recip,
            notBefore: Date(), notAfter: Date().addingTimeInterval(86400*90),
            signer: signer, intoDirectory: kdmDir)
        print("REGEN_KDMS:\(out.map(\.lastPathComponent))")
    }

}
