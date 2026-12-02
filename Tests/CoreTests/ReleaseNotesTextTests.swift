import XCTest
@testable import AlphaSubCore

/// Release notes are feed data shown as Markdown; a link in them is opened by
/// whatever handles its scheme, under any text (review of the public feed,
/// 2026-12-01). Only https links stay links.
final class ReleaseNotesTextTests: XCTestCase {

    private func links(_ markdown: String) -> [String] {
        ReleaseNotesText.inline(markdown).runs.compactMap { $0.link?.absoluteString }
    }

    private func text(_ markdown: String) -> String {
        String(ReleaseNotesText.inline(markdown).characters)
    }

    func testAnHTTPSLinkStaysALink() {
        XCTAssertEqual(links("See the [release page](https://github.com/cobaltfilms/AlphaSub/releases)."),
                       ["https://github.com/cobaltfilms/AlphaSub/releases"])
        XCTAssertEqual(links("<https://github.com/cobaltfilms/AlphaSub>"),
                       ["https://github.com/cobaltfilms/AlphaSub"])
        XCTAssertEqual(links("[x](HTTPS://Example.org/a)"), ["HTTPS://Example.org/a"])
    }

    func testEveryOtherLinkIsOnlyItsText() {
        for target in ["file:///System/Applications/Utilities/Terminal.app",
                       "file:///Volumes/share/Notes.app",
                       "smb://guest:@files.example.org/share",
                       "afp://files.example.org/share",
                       "vnc://desk.example.org",
                       "ssh://root@host.example.org",
                       "shortcuts://run-shortcut?name=x",
                       "x-apple.systempreferences:com.apple.preference.security",
                       "javascript:alert(1)",
                       "data:text/html,x",
                       "mailto:someone@example.org",
                       "http://example.org/AlphaSUB.dmg",
                       "https://user:pw@example.org/a",
                       "https://github.com@example.org/a",
                       "https:///no-host",
                       "//example.org/a",
                       "relative/path"] {
            let markdown = "- **Fixed** a thing. [What\u{2019}s new](\(target)) and `code`."
            XCTAssertEqual(links(markdown), [], target)
            XCTAssertEqual(text(markdown), "- Fixed a thing. What\u{2019}s new and code.", target)
        }
    }

    func testOneRefusedLinkDoesNotTakeTheOthersWithIt() {
        XCTAssertEqual(links("[a](https://example.org/a) [b](file:///b) [c](https://example.org/c)"),
                       ["https://example.org/a", "https://example.org/c"])
    }

    func testEmphasisAndCodeSurvive() {
        let rendered = ReleaseNotesText.inline("**bold** and `code` and [gone](smb://x/y)")
        XCTAssertEqual(String(rendered.characters), "bold and code and gone")
        XCTAssertTrue(rendered.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(rendered.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    func testTextThatIsNotMarkdownIsShownAsItIs() {
        XCTAssertEqual(text("plain <b>text</b> & more"), "plain <b>text</b> & more")
        XCTAssertEqual(text(""), "")
    }
}
