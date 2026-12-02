import XCTest
import AlphaSubCore
import ASDCPBridge
@testable import AlphaSubDCPWrite

final class DCPSignerTests: XCTestCase {

    private var dir: URL!
    private var savedOrg: String!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-signer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        savedOrg = DCPSigner.organization
    }
    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
        DCPSigner.storeDirectoryOverride = nil
        DCPSigner.organization = savedOrg   // don't leak org into the real signer
    }

    /// Importing an external signer (leaf key + chain) installs it, marks it
    /// imported, survives `shared()` without regeneration, and signs; reverting
    /// drops the imported flag.
    func testImportExternalSignerChain() throws {
        // A "provided" chain: generate one into `dir` to stand in for a
        // facility/registered signer's PEM files.
        var err = [CChar](repeating: 0, count: 512)
        let gen = dir.path.withCString { d in "CobaltFilms".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(gen, 0, String(cString: err))

        // Point the signer store at an isolated temp dir (never the real one).
        let store = dir.appendingPathComponent("store")
        DCPSigner.storeDirectoryOverride = store

        // Import from the folder holding the generated PEMs.
        let signer = try DCPSigner.importChain(from: [dir])
        XCTAssertTrue(DCPSigner.isImported, "chain should be marked imported")
        XCTAssertTrue(FileManager.default.fileExists(atPath: signer.leafKey.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: signer.leafCert.path))

        // The identity reflects the imported leaf and the imported flag.
        let id = try XCTUnwrap(DCPSigner.currentIdentity())
        XCTAssertTrue(id.isImported)
        XCTAssertFalse(id.commonName.isEmpty)

        // `shared()` must NOT regenerate over the imported chain (same leaf key
        // bytes before/after).
        let before = try Data(contentsOf: signer.leafKey)
        _ = try DCPSigner.shared()
        let after = try Data(contentsOf: signer.leafKey)
        XCTAssertEqual(before, after, "shared() must not clobber an imported signer")

        // It actually signs a document.
        XCTAssertNoThrow(try signer.verifyCanSign())

        // Reverting to self-signed drops the imported flag.
        _ = try DCPSigner.regenerate(organization: "AlphaSub")
        XCTAssertFalse(DCPSigner.isImported, "regenerate should clear the imported flag")
    }

    /// Regenerating with an org name rebrands the self-signed leaf subject.
    func testRegenerateRebrandsOrganization() throws {
        DCPSigner.storeDirectoryOverride = dir.appendingPathComponent("store")
        _ = try DCPSigner.regenerate(organization: "Cobalt Films")
        let id = try XCTUnwrap(DCPSigner.currentIdentity())
        XCTAssertFalse(id.isImported)
        // The leaf CN embeds the org (CS.<org>.SMPTE.LEAF per the generator).
        XCTAssertTrue(id.commonName.contains("Cobalt Films"),
                      "leaf CN should carry the org, got \(id.commonName)")
        XCTAssertEqual(DCPSigner.organization, "Cobalt Films")
    }

    /// SMPTE ST 430-2 §6.2 rule 18: a child certificate's validity must be
    /// CONTAINED within its issuer's — start no earlier, end no later.
    ///
    /// Each certificate used to stamp itself from its own reading of the clock,
    /// so the three were taken a few milliseconds apart; when those
    /// milliseconds crossed a second boundary the leaf's dates landed one
    /// second after the root's and the chain violated the rule. The window is
    /// narrow, which is what made it dangerous: a chain is generated once, at
    /// install, and an unlucky one then signs every package that machine ever
    /// exports. ClairMeta has no rule-18 check, so nothing we had would notice.
    func testChainValidityIsNestedPerRule18() throws {
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { d in "Cobalt Films".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))

        func window(_ file: String) throws -> (start: String, end: String) {
            let out = try shellOpenSSL(["x509", "-in", dir.appendingPathComponent(file).path,
                                        "-noout", "-startdate", "-enddate"])
            let parts = out.split(separator: "\n").map(String.init)
            let start = try XCTUnwrap(parts.first { $0.hasPrefix("notBefore=") })
                .replacingOccurrences(of: "notBefore=", with: "")
            let end = try XCTUnwrap(parts.first { $0.hasPrefix("notAfter=") })
                .replacingOccurrences(of: "notAfter=", with: "")
            return (start, end)
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d HH:mm:ss yyyy zzz"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        func parse(_ s: String) throws -> Date {
            try XCTUnwrap(fmt.date(from: s.replacingOccurrences(of: "  ", with: " ")),
                          "could not parse \(s)")
        }

        let root = try window("root.pem")
        let inter = try window("intermediate.pem")
        let leaf = try window("leaf.pem")

        for (child, parent, label) in [(inter, root, "intermediate in root"),
                                       (leaf, inter, "leaf in intermediate")] {
            let cs = try parse(child.start), ce = try parse(child.end)
            let ps = try parse(parent.start), pe = try parse(parent.end)
            XCTAssertGreaterThanOrEqual(cs, ps, "\(label): child starts before its issuer")
            XCTAssertLessThanOrEqual(ce, pe, "\(label): child outlives its issuer — rule 18")
        }

        // All three are stamped from ONE reading of the clock, so the starts are
        // identical rather than merely ordered. That is what removes the race.
        XCTAssertEqual(root.start, leaf.start,
                       "all certificates must share one issue instant")
        // And the lifetimes are genuinely nested, not merely equal, so a
        // second's drift could never breach the rule again.
        XCTAssertNotEqual(root.end, leaf.end, "leaf should expire before the root")
    }

    /// No certificate may be valid past 2037: beyond 19 January 2038 a signed
    /// 32-bit time_t overflows, ClairMeta warns, and Barco ICMPs are reported
    /// to reject the CPL signature. easyDCP's chain ends 28–31 Dec 2037.
    func testNoCertificateOutlives2037() throws {
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { d in "Cobalt Films".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        // `-checkend` is relative to now; compare against the absolute limit.
        let limit = Date(timeIntervalSince1970: 2_145_916_800)   // 2038-01-01Z
        let fmt = DateFormatter()
        fmt.dateFormat = "MMM d HH:mm:ss yyyy zzz"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        var ends: [Date] = []
        for file in ["root.pem", "intermediate.pem", "leaf.pem"] {
            let out = try shellOpenSSL(["x509", "-in", dir.appendingPathComponent(file).path,
                                        "-noout", "-enddate"])
            let raw = out.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "notAfter=", with: "")
                .replacingOccurrences(of: "  ", with: " ")
            let end = try XCTUnwrap(fmt.date(from: raw), raw)
            XCTAssertLessThan(end, limit, "\(file) is valid past 2037")
            ends.append(end)
        }
        // Under ClairMeta's "past 10 years" line (now + 3650 days), and close
        // to it: the chain lasts as long as that line allows.
        for end in ends {
            XCTAssertLessThan(end.timeIntervalSinceNow, 3650 * 86_400, "ClairMeta would warn")
        }
        XCTAssertGreaterThan(ends[2].timeIntervalSinceNow, 3640 * 86_400,
                             "the leaf should last about ten years")
        XCTAssertGreaterThan(ends[0], ends[1]); XCTAssertGreaterThan(ends[1], ends[2])
    }

    func testANewerChainIsNeverDowngraded() {
        XCTAssertTrue(DCPSigner.needsRegeneration(stored: nil))
        XCTAssertTrue(DCPSigner.needsRegeneration(stored: "5"))
        XCTAssertTrue(DCPSigner.needsRegeneration(stored: "6"))
        XCTAssertFalse(DCPSigner.needsRegeneration(stored: "7"))
        XCTAssertFalse(DCPSigner.needsRegeneration(stored: "8"), "a newer build's chain stays")
        XCTAssertTrue(DCPSigner.needsRegeneration(stored: "garbage"))
    }

    /// A chain with under five years left is reissued; a fresh one is not.
    func testALeafCloseToExpiryIsRenewed() throws {
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { d in "Cobalt Films".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))
        let leaf = dir.appendingPathComponent("leaf.pem")
        let end = try XCTUnwrap(DCPSigner.notAfter(ofPEM: leaf))
        XCTAssertFalse(DCPSigner.leafNeedsRenewal(leaf))
        XCTAssertFalse(DCPSigner.leafNeedsRenewal(leaf, now: end.addingTimeInterval(-6 * 365 * 86_400)))
        XCTAssertTrue(DCPSigner.leafNeedsRenewal(leaf, now: end.addingTimeInterval(-4 * 365 * 86_400)))
        XCTAssertTrue(DCPSigner.leafNeedsRenewal(dir.appendingPathComponent("missing.pem")))
    }

    private func shellOpenSSL(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// SMPTE ST 430-2 §5 requires AuthorityKeyIdentifier in every certificate
    /// — root included — and specifies that AuthorityCertIssuer and
    /// AuthorityCertSerialNumber carry "the unique identifier for the issuer's
    /// certificate". §6.2 rule 14 then looks the issuer up by exactly those
    /// fields and rejects the certificate when the lookup fails.
    ///
    /// We shipped an AKI containing only the key hash. Every file validator we
    /// have — ClairMeta, dcp_inspect, easyDCP — passed the package, because
    /// they check only that the extension exists. A Doremi performing rule 14
    /// refused the show outright:
    ///
    ///     Echec du chargement du Show.
    ///     Motif: DBCHECK_CERT_MISSING_AUTHORITYKEY
    ///
    /// So this asserts the two fields the lookup actually uses, on every
    /// certificate in the chain. Presence of the extension is not enough.
    func testAuthorityKeyIdentifierCarriesIssuerAndSerial() throws {
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { d in "Cobalt Films".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))

        for file in ["root.pem", "intermediate.pem", "leaf.pem"] {
            // Parsed from -text rather than -ext: /usr/bin/openssl on macOS is
            // LibreSSL, which has no -ext. The extension's values are the lines
            // indented deeper than its own header line.
            let text = try shellOpenSSL(["x509", "-in", dir.appendingPathComponent(file).path,
                                         "-noout", "-text"])
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            guard let header = lines.firstIndex(where: {
                $0.contains("X509v3 Authority Key Identifier")
            }) else {
                return XCTFail("\(file): no AuthorityKeyIdentifier at all")
            }
            func indent(_ l: Substring) -> Int { l.prefix { $0 == " " }.count }
            let depth = indent(lines[header])
            let body = lines[(header + 1)...]
                .prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty && indent($0) > depth }
                .joined(separator: "\n")
            XCTAssertFalse(body.isEmpty, "\(file): AuthorityKeyIdentifier has no body")

            XCTAssertTrue(body.contains("keyid:"),
                          "\(file): AKI has no keyIdentifier")
            XCTAssertTrue(body.contains("DirName:"),
                          "\(file): AKI has no AuthorityCertIssuer — ST 430-2 rule 14 "
                          + "looks the issuer up by this, and a Doremi rejects the show "
                          + "with DBCHECK_CERT_MISSING_AUTHORITYKEY without it")
            XCTAssertTrue(body.contains("serial:"),
                          "\(file): AKI has no AuthorityCertSerialNumber")
        }
    }

    /// The generated chain must validate with `openssl verify` (root → leaf).
    func testGeneratedChainVerifiesWithOpenSSL() throws {
        let signer = DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))
        // Generate directly into dir via the internal path.
        var err = [CChar](repeating: 0, count: 512)
        let status = dir.path.withCString { d in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        XCTAssertEqual(status, 0, String(cString: err))

        for name in ["root.pem", "intermediate.pem", "leaf.pem", "leaf.key"] {
            XCTAssertTrue(FileManager.default.fileExists(
                atPath: dir.appendingPathComponent(name).path), "\(name) missing")
        }

        guard let openssl = ["/opt/homebrew/bin/openssl", "/usr/bin/openssl"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("openssl not found")
        }
        // Chain of trust: leaf verified against root+intermediate.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: openssl)
        p.arguments = ["verify", "-CAfile", signer.rootCert.path,
                       "-untrusted", signer.interCert.path, signer.leafCert.path]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run(); p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0, "openssl verify failed: \(text)")
        XCTAssertTrue(text.contains("OK"), text)

        // dnQualifier present on the leaf subject (SMPTE 430-2).
        let sp = Process()
        sp.executableURL = URL(fileURLWithPath: openssl)
        sp.arguments = ["x509", "-in", signer.leafCert.path, "-noout", "-subject"]
        let so = Pipe(); sp.standardOutput = so
        try sp.run(); sp.waitUntilExit()
        let subject = String(data: so.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertTrue(subject.lowercased().contains("dnqualifier"), "subject: \(subject)")
    }

    /// Signing a CPL appends a valid enveloped signature; the SignedInfo
    /// digest+RSA re-verify against the leaf public key.
    func testSignedCPLStructureAndReverify() throws {
        var err = [CChar](repeating: 0, count: 512)
        _ = dir.path.withCString { d in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        let signer = DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))

        let cpl = """
        <?xml version="1.0" encoding="UTF-8"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <ContentTitleText>Signed Test</ContentTitleText>
          <ReelList/>
        </CompositionPlaylist>
        """
        let cplURL = dir.appendingPathComponent("cpl.xml")
        try cpl.write(to: cplURL, atomically: true, encoding: .utf8)
        try signer.sign(xml: cplURL)

        let signed = try String(contentsOf: cplURL, encoding: .utf8)
        XCTAssertTrue(signed.contains("<Signer"))
        XCTAssertTrue(signed.contains("Signature"))
        XCTAssertTrue(signed.contains("X509Certificate"))
        XCTAssertTrue(signed.contains("rsa-sha256"))
        // DCI/SMPTE 429-8 mandates INCLUSIVE c14n, not exclusive.
        XCTAssertTrue(signed.contains("REC-xml-c14n-20010315"))
        XCTAssertFalse(signed.contains("xml-exc-c14n#"))
        // The xmldsig schema requires X509IssuerName + X509SerialNumber to be
        // wrapped in X509IssuerSerial — a bare X509IssuerName under X509Data is
        // rejected by strict readers (EasyDCP Player). Lock that in.
        XCTAssertTrue(signed.contains("X509IssuerSerial"),
                      "Signer KeyInfo must wrap issuer/serial in X509IssuerSerial")
        XCTAssertTrue(signed.contains("X509IssuerName"))
        XCTAssertTrue(signed.contains("X509SerialNumber"))
        // Well-formed after signing.
        XCTAssertNoThrow(try XMLDocument(data: Data(signed.utf8), options: []))

        // Verify the enveloped signature end-to-end with xmlsec1 when present.
        if let xmlsec = ["/opt/homebrew/bin/xmlsec1", "/usr/local/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: xmlsec)
            p.arguments = ["--verify", "--trusted-pem", signer.rootCert.path,
                           "--untrusted-pem", signer.interCert.path, cplURL.path]
            let out = Pipe(); p.standardOutput = out; p.standardError = out
            try p.run(); p.waitUntilExit()
            let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTAssertEqual(p.terminationStatus, 0, "xmlsec1 verify failed: \(text)")
        }
    }
}

extension DCPSignerTests {
    /// A signed package: both the CPL and PKL carry valid signatures, and
    /// the PKL's CPL hash matches the SIGNED CPL on disk (sign-before-hash).
    func testSignedPackageCPLAndPKLVerify() throws {
        registerAllFormats()
        var err = [CChar](repeating: 0, count: 512)
        _ = dir.path.withCString { d in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        let signer = DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))

        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [Subtitle(startTime: Timecode.fromSeconds(1, frameRate: .fps24),
                                    endTime: Timecode.fromSeconds(3, frameRate: .fps24),
                                    textBlocks: [TextBlock(plainText: "Signé")])]
        let request = DCPPackageWriter.Request(
            packageName: "Signed_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
            contentKind: "test", standard: .interop,
            versions: [DCPPackageWriter.SubtitleVersion(
                cplName: "Signed_TST_F_XX-FR_INT_51_2K_ALS_20260726_ALS_IOP_OV",
                reels: [DCPPackageWriter.ReelSubtitles(track: track)])],
            frameRate: .fps24, signer: signer)
        let result = try DCPPackageWriter.write(request, into: dir)

        let files = try FileManager.default.contentsOfDirectory(atPath: result.packageURL.path)
        let cplName = try XCTUnwrap(files.first { $0.hasSuffix("_CPL.xml") })
        let pklName = try XCTUnwrap(files.first { $0.hasSuffix("_PKL.xml") })
        let cpl = try String(contentsOf: result.packageURL.appendingPathComponent(cplName), encoding: .utf8)
        let pkl = try String(contentsOf: result.packageURL.appendingPathComponent(pklName), encoding: .utf8)
        XCTAssertTrue(cpl.contains("Signature") && cpl.contains("X509Certificate"))
        XCTAssertTrue(pkl.contains("Signature"))

        // PKL's CPL-asset hash must match the SIGNED CPL on disk.
        let cplData = try Data(contentsOf: result.packageURL.appendingPathComponent(cplName))
        let hash = Data(Insecure.SHA1.hash(data: cplData)).base64EncodedString()
        XCTAssertTrue(pkl.contains(hash), "PKL must hash the signed CPL, not the unsigned one")

        // xmlsec1 verifies both if present.
        if let xmlsec = ["/opt/homebrew/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            for name in [cplName, pklName] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: xmlsec)
                p.arguments = ["--verify", "--trusted-pem", signer.rootCert.path,
                               "--untrusted-pem", signer.interCert.path,
                               result.packageURL.appendingPathComponent(name).path]
                let out = Pipe(); p.standardOutput = out; p.standardError = out
                try p.run(); p.waitUntilExit()
                let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                XCTAssertEqual(p.terminationStatus, 0, "\(name): \(text)")
            }
        }
    }

    /// Signing must not flatten the document.
    ///
    /// The signer used to parse with `XML_PARSE_NOBLANKS` and save with
    /// `format = 0`, which stripped every indentation node and then wrote the
    /// tree "as-is" — so a CPL the writer had carefully indented shipped as one
    /// multi-kilobyte line, unreadable beside easyDCP's and Resolve's output.
    /// Every other test in this file passed throughout, because they all check
    /// `contains(...)` and none of them looks at shape.
    ///
    /// The two assertions have to travel together: keeping the blanks is only
    /// safe because the Reference digest is taken before the Signature is
    /// added and the tree is written verbatim afterwards. If someone
    /// "restores" NOBLANKS, or compensates with `format = 1` (re-indenting
    /// *after* the digest), one of these two fails.
    func testSigningPreservesDocumentFormatting() throws {
        var err = [CChar](repeating: 0, count: 512)
        _ = dir.path.withCString { d in "AlphaSub".withCString { o in
            asdcpb_generate_signer_chain(d, o, &err, 512) } }
        let signer = DCPSigner(
            rootCert: dir.appendingPathComponent("root.pem"),
            interCert: dir.appendingPathComponent("intermediate.pem"),
            leafCert: dir.appendingPathComponent("leaf.pem"),
            leafKey: dir.appendingPathComponent("leaf.key"))

        let cpl = """
        <?xml version="1.0" encoding="UTF-8" standalone="no"?>
        <CompositionPlaylist xmlns="http://www.smpte-ra.org/schemas/429-7/2006/CPL">
          <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
          <ContentTitleText>Formatting</ContentTitleText>
          <ReelList>
            <Reel>
              <Id>urn:uuid:\(UUID().uuidString.lowercased())</Id>
            </Reel>
          </ReelList>
        </CompositionPlaylist>
        """
        let url = dir.appendingPathComponent("fmt.xml")
        try cpl.write(to: url, atomically: true, encoding: .utf8)
        try signer.sign(xml: url)

        let signed = try String(contentsOf: url, encoding: .utf8)

        // 1. The body the writer indented is still indented.
        XCTAssertTrue(signed.contains("\n  <Id>urn:uuid:"),
                      "the CPL body lost its indentation to the signer")
        XCTAssertTrue(signed.contains("\n    <Reel>"),
                      "nested indentation must survive signing too")

        // 2. And it still verifies. Whitespace is part of the signed octets,
        // so a formatting change that is not digest-safe shows up here.
        guard let xmlsec = ["/opt/homebrew/bin/xmlsec1", "/usr/local/bin/xmlsec1"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("xmlsec1 not installed — cannot prove the signature still verifies")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: xmlsec)
        p.arguments = ["--verify", "--trusted-pem", signer.rootCert.path,
                       "--untrusted-pem", signer.interCert.path, url.path]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run(); p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(p.terminationStatus, 0,
                       "indentation is inside the signed octets — verify failed: \(text)")
    }
}
import CryptoKit
import AlphaSubFormats
