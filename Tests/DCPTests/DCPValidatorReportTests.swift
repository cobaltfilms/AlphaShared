import XCTest
@testable import AlphaSubCore
@testable import AlphaSubDCPRead

// MARK: - The QC report says one thing
//
// Reported on a two-CPL test package: the banner read WARNING, the line under
// it "472 / 472 checks passed — 0 error(s), 0 warning(s), 3 note(s)", the
// Warnings tile 0 — and further down, two rows marked WARN.
//
// All three were right about something different. ClairMeta's multi-CPL
// annotation finding had been demoted to a note in the findings lists, left a
// warning in the table of checks, and the verdict turned amber on notes alone.
// The report is now read off one list of checks, and these hold it there.

final class DCPValidatorReportTests: XCTestCase {

    typealias Check = DCPValidator.CheckResult

    // MARK: Fixtures

    private func entry(_ id: String, _ description: String, module: String = "",
                       stack: [String] = [], doc: String = "", bypass: Bool = false,
                       _ messages: [(String, String)] = []) -> [String: Any] {
        ["id": id, "check": description, "module": module, "stack": stack, "doc": doc,
         "bypass": bypass,
         "messages": messages.map { ["level": $0.0, "message": $0.1] }]
    }

    private func report(_ checks: [[String: Any]], cplCount: Int = 1,
                        package: [String: Any]? = nil,
                        toolError: String? = nil) -> DCPValidator.Report {
        var obj: [String: Any] = ["checks": checks, "cplCount": cplCount]
        if let package { obj["package"] = package }
        if let toolError { obj["toolError"] = toolError }
        return DCPValidator.report(fromClairMetaOutput: obj, packageName: "Film_OV",
                                   deepAnalysisRan: true)
    }

    private let twoCPLs: [String: Any] = [
        "validator": "ClairMeta 1.6.2", "schema": "Interop", "type": "OV",
        "size": 17_083_846_546, "files": 9,
        "cpls": [
            ["Id": "c074831b", "ContentTitleText": "Film_SHR_S_EN-XX_OV", "FileName": "a_CPL.xml",
             "ContentKind": "short", "TotalDuration": 29773, "TotalTimeCodeDuration": "00:20:40:13",
             "EditRate": 24, "FrameRate": 24, "ScreenAspectRatio": 2.39, "Resolution": "2048x858",
             "Stereoscopic": false, "Encrypted": false, "ChannelCount": 6,
             "ChannelConfiguration": "Unknown", "SoundLanguage": "Unknown",
             "Picture": true, "Sound": true, "Subtitle": false, "Type": "OV", "Reels": 1,
             "Signed": true],
            ["Id": "cbe4c5a3", "ContentTitleText": "Film_SHR_S_EN-EN_OV", "FileName": "b_CPL.xml",
             "ContentKind": "short", "TotalDuration": 29773, "Picture": true, "Sound": true,
             "Subtitle": true, "Type": "OV", "Reels": 1, "Signed": true],
        ],
        "assets": [
            ["id": "607edbf0", "path": "607edbf0_video.mxf", "type": "application/x-smpte-mxf;asdcpKind=Picture",
             "size": 16_011_296_764, "kind": "Picture", "hash": true],
            ["id": "33dd1349", "path": "sub/font.ttf", "type": "application/ttf", "size": 45952,
             "kind": "", "hash": NSNull()],
        ],
    ]

    /// The package from the report: two CPLs, the PKL annotation their common
    /// part, ClairMeta warning once per CPL about a rule it had just passed.
    private func multiCPLReport() -> DCPValidator.Report {
        report([
            entry("check_cpl_xml", "CPL XML syntax and structure check.", module: "cpl", stack: ["a_CPL.xml"]),
            entry("check_cpl_xml", "CPL XML syntax and structure check.", module: "cpl", stack: ["b_CPL.xml"]),
            entry("check_cpl_contenttitle_pklannotationtext_match",
                  "CPL ContentTitleText and PKL AnnotationText shall match.", module: "cpl",
                  stack: ["a_CPL.xml"],
                  [("warning", "CPL ContentTitleText / PKL AnnotationText mismatch : Film_SHR_S_EN-XX_OV / Film_SHR_S_EN")]),
            entry("check_cpl_contenttitle_pklannotationtext_match",
                  "CPL ContentTitleText and PKL AnnotationText shall match.", module: "cpl",
                  stack: ["b_CPL.xml"],
                  [("warning", "CPL ContentTitleText / PKL AnnotationText mismatch : Film_SHR_S_EN-EN_OV / Film_SHR_S_EN")]),
            entry("check_sound_cpl_channels", "Sound max channels count.", module: "sound",
                  stack: ["a_CPL.xml", "audio.mxf"]),
        ], cplCount: 2, package: twoCPLs)
    }

    // MARK: The reported contradiction

    func testADemotedFindingIsANoteInEveryPlaceTheReportCounts() {
        let report = multiCPLReport()

        // The lists the app shows.
        XCTAssertTrue(report.warnings.isEmpty)
        XCTAssertTrue(report.errors.isEmpty)
        XCTAssertEqual(report.info.count, 2)
        XCTAssertTrue(report.info[0].message.hasPrefix("Known ClairMeta defect"))
        XCTAssertTrue(report.info[0].message.hasSuffix("Film_SHR_S_EN-XX_OV / Film_SHR_S_EN"))

        // The checks themselves: the same two runs, and no warning among them.
        XCTAssertFalse(report.checks.contains { $0.status == .warn })
        XCTAssertEqual(report.checks.filter { $0.status == .note }.count, 2)

        // The numbers and the verdict.
        XCTAssertEqual(report.tally, DCPValidator.Tally(passed: 2, notes: 1, warnings: 0, failed: 0, skipped: 0))
        XCTAssertEqual(report.verdict, .passed)
        XCTAssertTrue(report.valid)

        // And the page.
        let html = report.htmlReport(application: "AlphaDCP 1.4.3")
        XCTAssertTrue(html.contains(">PASSED<"))
        XCTAssertFalse(html.contains("PASSED WITH WARNINGS"))
        XCTAssertFalse(html.contains("p-warn\""), "nothing on the page is marked as a warning")
        XCTAssertTrue(html.contains("All 3 checks passed, one of them with a note for the record."))
    }

    /// Notes are for the record. Only a warning turns the verdict amber, and
    /// only an error turns it red.
    func testTheVerdictFollowsTheWorstCheck() {
        let note = entry("check_dcnc_field_date", "Composition Date validation.", module: "isdcf_dcnc",
                         [("info", "Date is in the future")])
        let warning = entry("check_assets_cpl_filename_uuid", "CPL assets file name UUID check.",
                            module: "cpl", [("warning", "UUID not in the file name")])
        let error = entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl",
                          [("error", "Hash mismatch")])
        let pass = entry("check_am_xml", "AssetMap XML syntax and structure check.", module: "am")

        XCTAssertEqual(report([pass]).verdict, .passed)
        XCTAssertEqual(report([pass, note]).verdict, .passed)
        XCTAssertEqual(report([pass, note, warning]).verdict, .warning)
        XCTAssertEqual(report([pass, note, warning, error]).verdict, .failed)

        XCTAssertTrue(report([pass, warning]).valid, "a warning does not make a package invalid")
        XCTAssertFalse(report([pass, error]).valid)
    }

    func testTheSummaryLineSaysWhatTheVerdictSays() {
        let pass = entry("check_am_xml", "AssetMap XML syntax and structure check.", module: "am")
        let warning = entry("check_x", "X.", [("warning", "w")])
        let error = entry("check_y", "Y.", [("error", "e1"), ("error", "e2")])
        XCTAssertEqual(report([pass]).summary, "QC passed — DCP is valid.")
        XCTAssertEqual(report([pass, warning]).summary, "QC passed with 1 warning(s).")
        XCTAssertEqual(report([pass, warning, error]).summary, "QC found 2 error(s).")
        XCTAssertEqual(multiCPLReport().summary, "QC passed with notes.")
    }

    // MARK: A check is a row

    /// ClairMeta runs a check once per composition, per track file, per
    /// certificate. The reader counts checks, so the report does.
    func testRunsOfTheSameCheckAreOneRow() {
        let report = multiCPLReport()
        XCTAssertEqual(report.checks.count, 5)
        XCTAssertEqual(report.groups.count, 3)
        XCTAssertEqual(report.totalChecks, 3)
        let xml = report.groups.first { $0.identifier == "check_cpl_xml" }
        XCTAssertEqual(xml?.runs.count, 2)
        XCTAssertEqual(xml?.name, "CPL XML syntax and structure check")
    }

    func testACheckThatFailsOnOneFileHasFailed() {
        let report = report([
            entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl", stack: ["PKL.xml", "a.mxf"]),
            entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl", stack: ["PKL.xml", "b.mxf"],
                  [("error", "Hash mismatch")]),
            entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl", stack: ["PKL.xml", "c.mxf"]),
        ])
        XCTAssertEqual(report.groups.count, 1)
        XCTAssertEqual(report.groups[0].status, .fail)
        XCTAssertEqual(report.tally.failed, 1)
        XCTAssertEqual(report.tally.passed, 0)
    }

    /// What the tiles show adds up to the number beside them — the property
    /// whose absence was the bug.
    func testTheCountsAddUp() {
        let report = report([
            entry("check_a", "A."), entry("check_b", "B.", [("info", "i")]),
            entry("check_c", "C.", [("warning", "w")]), entry("check_d", "D.", [("error", "e")]),
            entry("check_e", "E.", bypass: true),
        ])
        let tally = report.tally
        XCTAssertEqual(tally.passed + tally.notes + tally.warnings + tally.failed, tally.total)
        XCTAssertEqual(tally.total, 4, "a check that did not apply is not one that ran")
        XCTAssertEqual(tally.skipped, 1)
        XCTAssertEqual(report.groups.first { $0.identifier == "check_e" }?.status, .skipped)
    }

    func testProblemsComeFirstWithinAFamily() {
        let report = report([
            entry("check_cpl_a", "A.", module: "cpl"),
            entry("check_cpl_b", "B.", module: "cpl", [("info", "i")]),
            entry("check_cpl_c", "C.", module: "cpl", [("error", "e")]),
            entry("check_cpl_d", "D.", module: "cpl"),
            entry("check_am_xml", "AssetMap XML.", module: "am"),
        ])
        XCTAssertEqual(report.groups.map(\.identifier),
                       ["check_am_xml", "check_cpl_c", "check_cpl_b", "check_cpl_a", "check_cpl_d"],
                       "the package family leads; within a family, errors, notes, then running order")
    }

    // MARK: Families

    func testAClairMetaCheckBelongsToTheFamilyOfItsModule() {
        typealias C = DCPValidator.Category
        XCTAssertEqual(C.forClairMeta(module: "global", check: "check_dcp_foreign_files"), .package)
        XCTAssertEqual(C.forClairMeta(module: "vol", check: "check_vol_xml"), .package)
        XCTAssertEqual(C.forClairMeta(module: "am", check: "check_assets_am_size"), .package)
        XCTAssertEqual(C.forClairMeta(module: "pkl", check: "check_assets_pkl_hash"), .packingList)
        XCTAssertEqual(C.forClairMeta(module: "cpl", check: "check_cpl_reel_duration"), .composition)
        XCTAssertEqual(C.forClairMeta(module: "isdcf_dcnc", check: "check_dcnc_compliance"), .naming)
        XCTAssertEqual(C.forClairMeta(module: "picture", check: "check_picture_cpl_resolution"), .picture)
        XCTAssertEqual(C.forClairMeta(module: "sound", check: "check_sound_cpl_channels"), .sound)
        XCTAssertEqual(C.forClairMeta(module: "subtitle", check: "check_subtitle_cpl_font"), .timedText)
        XCTAssertEqual(C.forClairMeta(module: "atmos", check: "check_atmos_cpl_objects"), .immersiveAudio)
        // The module decides, not the name: this one lives in the signature
        // module and its name starts like nothing else in it.
        XCTAssertEqual(C.forClairMeta(module: "sign", check: "check_xml_certif_issuer_coherence"), .signature)
    }

    /// A ClairMeta whose modules could not be introspected still gets its
    /// checks filed, from their names.
    func testWithoutAModuleTheNameDecides() {
        typealias C = DCPValidator.Category
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_assets_pkl_size"), .packingList)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_assets_cpl_cut"), .composition)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_assets_am_path"), .package)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_dcp_hidden_files"), .package)
        XCTAssertEqual(C.forClairMeta(module: "", check: "certif_der_decoding"), .signature)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_xml_certif_serial_coherence"), .signature)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_document_signature"), .signature)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_dcnc_field_date"), .naming)
        XCTAssertEqual(C.forClairMeta(module: "", check: "check_something_new"), .other)
    }

    func testTheClauseComesFromTheDocstring() {
        let doc = """
        CPL Issue Date validation.

                References:
                    SMPTE ST 429-7:2006 6.4
                    https://example.org/not-for-print
                    DCI DCSS (v1.3) 5.4.3.7
        """
        XCTAssertEqual(DCPValidator.references(inDocstring: doc),
                       "SMPTE ST 429-7:2006 6.4; DCI DCSS (v1.3) 5.4.3.7")
        XCTAssertEqual(DCPValidator.references(inDocstring: "A check.\n\n    References: N/A\n"), "")
        XCTAssertEqual(DCPValidator.references(inDocstring: "A check with no block."), "")
    }

    // MARK: What a run looked at

    func testACompositionIsNamedByItsTitle() {
        let report = multiCPLReport()
        let sound = report.checks.first { $0.identifier == "check_sound_cpl_channels" }
        XCTAssertEqual(sound?.subject, ["CPL Film_SHR_S_EN-XX_OV", "audio.mxf"])
    }

    func testThePackageItselfIsNotASubjectAndPathsLoseTheirFolders() {
        XCTAssertEqual(DCPValidator.subject(forStack: [""], labels: [:]), [])
        XCTAssertEqual(DCPValidator.subject(forStack: ["ASSETMAP", "sub/dir/font.ttf"], labels: [:]),
                       ["ASSETMAP", "font.ttf"])
        XCTAssertEqual(DCPValidator.subject(forStack: ["PKL.xml", "Certificate 2"], labels: [:]),
                       ["PKL.xml", "Certificate 2"])
    }

    /// One packing list is "the PKL"; with several, each keeps its file name
    /// so they can be told apart.
    func testThePackingListIsCalledWhatItIs() {
        var package = DCPValidator.PackageSummary()
        package.packingLists = ["432b42d8_PKL.xml"]
        XCTAssertEqual(DCPValidator.subject(forStack: ["432b42d8_PKL.xml", "video.mxf"],
                                            labels: package.documentLabels),
                       ["PKL", "video.mxf"])
        package.packingLists = ["a_PKL.xml", "b_PKL.xml"]
        XCTAssertEqual(DCPValidator.subject(forStack: ["b_PKL.xml", "video.mxf"],
                                            labels: package.documentLabels),
                       ["PKL b_PKL.xml", "video.mxf"])
    }

    /// What every run of a check shares is said once: six assets hashed
    /// against the same packing list do not each repeat its name.
    func testWhatRunsShareIsFactoredOut() {
        func run(_ subject: [String]) -> Check { Check(name: "c", subject: subject) }
        XCTAssertEqual(ReportHTML.sharedContext(of: [run(["PKL", "a.mxf"]), run(["PKL", "b.mxf"])]), ["PKL"])
        XCTAssertEqual(ReportHTML.sharedContext(of: [run(["CPL A", "a.mxf"]), run(["CPL B", "a.mxf"])]), [])
        XCTAssertEqual(ReportHTML.sharedContext(of: [run(["CPL A"]), run(["CPL B"])]), [])
        XCTAssertEqual(ReportHTML.sharedContext(of: [run(["PKL", "a.mxf"])]), [],
                       "a single run has nothing to share")
        XCTAssertEqual(ReportHTML.sharedContext(of: [run(["PKL", "Certificate 1"]), run(["PKL"])]), [],
                       "a run that is only the shared part keeps it as its own")
    }

    // MARK: What ClairMeta says that is not about the package

    func testASuppressedFindingIsLeftOut() {
        let report = report([entry("check_a", "A.", [("silent", "suppressed by the profile")])])
        XCTAssertEqual(report.checks[0].status, .pass)
        XCTAssertTrue(report.info.isEmpty)
    }

    /// A missing asdcp tool is a gap in the tooling. It is said once, as such,
    /// and the check it came from is not a failed check.
    func testAMissingToolIsNotAFinding() {
        let report = report([
            entry("check_subtitle_cpl_xml", "Subtitle XML file syntax and structure validation.",
                  module: "subtitle", [("error", "asdcp-unwrap not available")]),
            entry("check_am_xml", "AssetMap XML.", module: "am"),
        ])
        XCTAssertTrue(report.errors.isEmpty)
        XCTAssertEqual(report.checks[0].status, .pass)
        XCTAssertNotNil(report.toolError)
        XCTAssertFalse(report.toolFailed, "the other checks ran, so there is a verdict")
        XCTAssertTrue(report.valid)
    }

    func testAValidatorThatCouldNotRunGivesNoVerdict() {
        let report = report([], toolError: "No module named clairmeta")
        XCTAssertTrue(report.toolFailed)
        XCTAssertFalse(report.valid)
        XCTAssertEqual(report.verdict, .incomplete)
        XCTAssertEqual(report.summary, "No module named clairmeta")
        XCTAssertTrue(report.htmlReport(application: "AlphaDCP 1.4.3").contains(">INCOMPLETE<"))
    }

    /// With one CPL the two fields must be equal, and a prefix is a real
    /// finding — the demotion is for the multi-CPL case only.
    func testASingleCPLAnnotationMismatchStaysAWarning() {
        let report = report([
            entry("check_cpl_contenttitle_pklannotationtext_match",
                  "CPL ContentTitleText and PKL AnnotationText shall match.", module: "cpl",
                  [("warning", "CPL ContentTitleText / PKL AnnotationText mismatch : Film_OV / Film")]),
        ], cplCount: 1)
        XCTAssertEqual(report.warnings.count, 1)
        XCTAssertEqual(report.verdict, .warning)
    }

    // MARK: The package overview

    func testThePackageIsDescribed() throws {
        let package = try XCTUnwrap(multiCPLReport().package)
        XCTAssertEqual(package.standard, "Interop")
        XCTAssertEqual(package.packageType, "OV")
        XCTAssertEqual(package.sizeBytes, 17_083_846_546)
        XCTAssertEqual(package.fileCount, 9)
        XCTAssertEqual(package.validator, "ClairMeta 1.6.2")
        XCTAssertEqual(package.compositions.count, 2)

        let first = package.compositions[0]
        XCTAssertEqual(first.title, "Film_SHR_S_EN-XX_OV")
        XCTAssertEqual(first.durationFrames, 29773)
        XCTAssertEqual(first.editRate, "24")
        XCTAssertEqual(first.aspectRatio, "2.39")
        XCTAssertEqual(first.soundChannels, 6)
        XCTAssertEqual(first.soundConfiguration, "", "ClairMeta's \"Unknown\" is a blank, not a value")
        XCTAssertTrue(first.signed)
        XCTAssertFalse(first.hasSubtitles)
        XCTAssertTrue(package.compositions[1].hasSubtitles)

        XCTAssertEqual(package.assets.count, 2)
        XCTAssertEqual(package.assets[0].hashVerified, true)
        XCTAssertNil(package.assets[1].hashVerified, "a hash that was not recomputed is not a verified one")
    }

    // MARK: The page

    func testThePageIsOrganisedByFamily() {
        let html = multiCPLReport().htmlReport(application: "AlphaDCP 1.4.3")
        XCTAssertTrue(html.hasPrefix("<!doctype html>"))
        XCTAssertTrue(html.contains("<title>DCP Validation Report — Film_OV — PASSED</title>"))
        XCTAssertTrue(html.contains("Summary by category"))
        XCTAssertTrue(html.contains("id=\"cat-composition\""))
        XCTAssertTrue(html.contains("id=\"cat-sound\""))
        XCTAssertFalse(html.contains("id=\"cat-picture\""), "a family with no check in it has no section")
        // One row per check, however many times it ran.
        XCTAssertEqual(html.components(separatedBy: "<summary>CPL XML syntax and structure check</summary>").count, 2)
        // Nothing here needs reading — a note is quoted under Findings — so
        // every family is folded.
        XCTAssertTrue(html.contains("<details class=\"cat\" id=\"cat-composition\">"))
        XCTAssertTrue(html.contains("<details class=\"cat\" id=\"cat-sound\">"))
        // What was validated, and by what.
        XCTAssertTrue(html.contains("Film_SHR_S_EN-EN_OV"))
        XCTAssertTrue(html.contains("2048 × 858"))
        XCTAssertTrue(html.contains("17.1 GB"))
        XCTAssertTrue(html.contains("AlphaDCP 1.4.3 · ClairMeta 1.6.2"))
        XCTAssertTrue(html.contains("Hash verified"))
    }

    /// A family with an error or a warning in it is open on arrival, and the
    /// row that raised it too.
    func testAFamilyThatNeedsReadingIsOpen() {
        let html = report([
            entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl",
                  stack: ["PKL.xml", "video.mxf"], [("error", "Hash mismatch")]),
            entry("check_am_xml", "AssetMap XML.", module: "am"),
        ]).htmlReport(application: "AlphaDCP")
        XCTAssertTrue(html.contains("<details class=\"cat\" id=\"cat-packingList\" open>"))
        XCTAssertTrue(html.contains("<details class=\"cat\" id=\"cat-package\">"))
        XCTAssertTrue(html.contains("<details open><summary>PKL assets hash check</summary>"))
        XCTAssertTrue(html.contains("1 of 2 checks failed."))
        XCTAssertTrue(html.contains("PKL.xml › video.mxf"))
    }

    /// The explanation is given once for the check, not once per composition.
    func testAnExplanationIsNotRepeatedPerRun() {
        let html = multiCPLReport().htmlReport(application: "AlphaDCP 1.4.3")
        XCTAssertEqual(html.components(separatedBy: "<p class=\"f-comment\">Known ClairMeta defect").count, 2)
    }

    /// A package of image subtitles runs every asset check thousands of
    /// times. The page stays a page: all of what was raised up to a limit,
    /// a sample of what passed, and the count of the rest.
    func testAThousandRunsDoNotMakeAThousandLines() {
        let quiet = (0..<1000).map {
            entry("check_assets_pkl_size", "PKL assets size check.", module: "pkl",
                  stack: ["PKL.xml", "sub/\($0).png"])
        }
        let noisy = (0..<300).map {
            entry("check_assets_pkl_hash", "PKL assets hash check.", module: "pkl",
                  stack: ["PKL.xml", "sub/\($0).png"], [("error", "Hash mismatch \($0)")])
        }
        let report = report(quiet + noisy)
        XCTAssertEqual(report.totalChecks, 2)
        XCTAssertEqual(report.errors.count, 300, "the app's own list is not shortened")

        let html = report.htmlReport(application: "AlphaDCP")
        XCTAssertTrue(html.contains("… and 960 more, not listed."))
        XCTAssertTrue(html.contains("… and 100 more of the same check, not listed."))
        XCTAssertTrue(html.contains("Hash mismatch 199"))
        XCTAssertFalse(html.contains("Hash mismatch 200"))
        XCTAssertLessThan(html.utf8.count, 200_000)
    }

    /// A report with nothing in it — the validator did not run and neither did
    /// anything else — does not say that nothing was found.
    func testAnEmptyReportDoesNotReassure() {
        let html = DCPValidator.Report(packageName: "P", toolError: "ClairMeta is not installed.",
                                       toolFailed: true).htmlReport(application: "AlphaDCP")
        XCTAssertFalse(html.contains("Nothing to report"))
        XCTAssertTrue(html.contains("ClairMeta is not installed."))
        XCTAssertTrue(html.contains(">INCOMPLETE<"))
    }

    func testWhatAPackageSaysIsEscaped() {
        let report = report([
            entry("check_x", "A <b>bold</b> check.", stack: ["a\"b.xml"],
                  [("error", "<script>alert('x')</script> & more")]),
        ])
        let html = report.htmlReport(application: "AlphaDCP")
        XCTAssertFalse(html.contains("<script>alert"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt; &amp; more"))
        XCTAssertTrue(html.contains("A &lt;b&gt;bold&lt;/b&gt; check"))
        XCTAssertTrue(html.contains("a&quot;b.xml"))
    }

    /// The document is in English whatever language the app runs in; the app's
    /// own list is in the app's language.
    func testThePageIsInEnglishAndTheAppListInItsLanguage() {
        let check = Check(name: "Embedded fonts cover the subtitle text",
                          identifier: "ST428-7-FONT-COVERAGE", category: .timedText,
                          source: .native,
                          messages: [.init(level: .error, text: "sub.mxf : aucun glyphe pour 'ë'.",
                                           reportText: "sub.mxf: no glyph for 'ë'.")])
        let report = DCPValidator.Report(packageName: "Film_OV", checks: [check])
        XCTAssertEqual(report.errors.first?.message, "sub.mxf : aucun glyphe pour 'ë'.")
        let html = report.htmlReport(application: "AlphaDCP")
        XCTAssertTrue(html.contains("sub.mxf: no glyph for &#39;ë&#39;."))
        XCTAssertFalse(html.contains("aucun glyphe"))
        XCTAssertTrue(html.contains(">FAILED<"))
        XCTAssertTrue(html.contains("1 of 1 check failed."))
    }

    func testSizesReadInEnglishWhateverTheLocale() {
        XCTAssertEqual(ReportHTML.bytes(1), "1 byte")
        XCTAssertEqual(ReportHTML.bytes(999), "999 bytes")
        XCTAssertEqual(ReportHTML.bytes(45_952), "46.0 kB")
        XCTAssertEqual(ReportHTML.bytes(1_072_440_154), "1.07 GB")
        XCTAssertEqual(ReportHTML.bytes(17_083_846_546), "17.1 GB")
    }

    // MARK: A real run, on demand
    //
    // QC_REPORT_JSON=<the JSON line the ClairMeta script printed>
    // QC_REPORT_OUT=<where to write the page>
    //
    // Renders a captured run so the page can be looked at in a browser.

    func testRenderACapturedRun() throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["QC_REPORT_JSON"], let output = env["QC_REPORT_OUT"] else {
            throw XCTSkip("set QC_REPORT_JSON and QC_REPORT_OUT to render a captured run")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: input))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let report = DCPValidator.report(fromClairMetaOutput: obj,
                                         packageName: env["QC_REPORT_NAME"] ?? "Package",
                                         deepAnalysisRan: true)
        try Data(report.htmlReport(application: "AlphaDCP 1.4.3").utf8)
            .write(to: URL(fileURLWithPath: output))
    }
}
