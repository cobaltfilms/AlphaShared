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

    // MARK: The feedback relay

    /// Reports go to the relay on its own name, never to a product website
    /// (the old one lived on the licence server, which went down).
    func testReportsGoToTheRelay() {
        XCTAssertEqual(FeedbackClient.endpoint.absoluteString,
                       "https://feedback.cobaltfilms.be/api/feedback")
    }

    func testTheIssueTheRelayCreatedIsRead() {
        let data = Data(#"{"ok":true,"url":"https://github.com/cobaltfilms/AlphaDCP/issues/9","number":9}"#.utf8)
        XCTAssertEqual(FeedbackClient.issueURL(in: data),
                       URL(string: "https://github.com/cobaltfilms/AlphaDCP/issues/9"))
    }

    /// Only a GitHub page is ever opened from the relay's answer.
    func testAnythingButAGitHubPageIsNotOpened() {
        for body in [#"{"url":"https://example.com/x"}"#, #"{"url":"http://github.com/x"}"#,
                     #"{"ok":true}"#, "not json"] {
            XCTAssertNil(FeedbackClient.issueURL(in: Data(body.utf8)), body)
        }
        XCTAssertNil(FeedbackClient.issueURL(in: nil))
    }
}
