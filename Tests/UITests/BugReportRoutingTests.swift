import XCTest
@testable import AlphaSubUI

/// Each app files its reports in its own public tracker.
final class BugReportRoutingTests: XCTestCase {

    func testAlphaDCPReportsGoToItsOwnRepository() {
        XCTAssertEqual(ReportingApp.issueRepository(forBundleIdentifier: "be.cobaltfilms.alphadcp"),
                       "cobaltfilms/AlphaDCP")
        XCTAssertEqual(BugReport.newIssueURL(repository: "cobaltfilms/AlphaDCP"),
                       "https://github.com/cobaltfilms/AlphaDCP/issues/new")
    }

    func testEverythingElseReportsToAlphaSUB() {
        for identifier in ["be.cobaltfilms.alphasub", "com.example.other", nil] as [String?] {
            XCTAssertEqual(ReportingApp.issueRepository(forBundleIdentifier: identifier),
                           "cobaltfilms/AlphaSub")
        }
    }

    /// Under `swift test` the bundle is not an app: the report goes to AlphaSUB.
    func testTheRunningBundleDecides() {
        XCTAssertEqual(BugReport.newIssueURL,
                       "https://github.com/\(ReportingApp.issueRepository)/issues/new")
        XCTAssertNotNil(URL(string: BugReport.newIssueURL))
    }
}
