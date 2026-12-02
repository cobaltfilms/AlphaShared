import XCTest
@testable import AlphaSubCore

/// Second pass on crafted text (security review 2026-12-02, L-1 re-review):
/// non-ASCII digits in timecodes, and XML nested deeper than any reader of
/// it can recurse.
final class CraftedTextShapeTests: XCTestCase {

    /// A Regex's `\d` matches Arabic-Indic and every other Unicode decimal
    /// digit; `Int(_:)` parses none of them, and the force unwrap after the
    /// match crashed on "00:00:٠١,000".
    func testNonASCIIDigitsAreNotATimecode() {
        for text in ["00:00:٠١:00", "00:00:٠١,000", "٠٠:00:01:00", "00:00:01.٠٠٠", "00:00:01:۱۲"] {
            XCTAssertThrowsError(try Timecode.parse(text, frameRate: .fps25), text)
        }
        XCTAssertEqual(try Timecode.parse("00:00:01:12", frameRate: .fps25).totalFrames, 37)
        XCTAssertEqual(try Timecode.parse("00:00:01,500", frameRate: .fps25).totalFrames, 38)
    }

    private func nested(_ depth: Int, open: String = "<a>", close: String = "</a>") -> Data {
        Data((String(repeating: open, count: depth) + String(repeating: close, count: depth)).utf8)
    }

    /// Every reader of a parsed document walks it recursively, and 100 000
    /// nested elements overflowed the stack.
    func testDeepNestingIsRefusedBeforeParsing() throws {
        XCTAssertNoThrow(try UntrustedXML.checkDepth(of: nested(UntrustedXML.maxDepth)))
        XCTAssertThrowsError(try UntrustedXML.checkDepth(of: nested(UntrustedXML.maxDepth + 1))) { error in
            XCTAssertEqual(error as? UntrustedXML.Refusal, .nestedTooDeep)
        }
        let started = Date()
        XCTAssertThrowsError(try UntrustedXML.document(data: nested(100_000)))
        XCTAssertThrowsError(try UntrustedXML.document(xmlString: String(decoding: nested(100_000), as: UTF8.self)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// What does not open an element does not count: closing and
    /// self-closing tags, comments, CDATA, processing instructions, and a `>`
    /// or `/>` inside a quoted attribute value.
    func testOnlyRealStartTagsCount() throws {
        let limit = 3
        let ok = """
            <?xml version="1.0"?><!-- <a><a><a><a> --><r x="a>b" y='/>'><s><![CDATA[<a><a><a><a>]]>\
            <e/><e x="1"/><e></e><t>text</t></s></r>
            """
        XCTAssertNoThrow(try UntrustedXML.checkDepth(of: Data(ok.utf8), limit: limit))
        XCTAssertThrowsError(try UntrustedXML.checkDepth(of: Data("<a><b><c><d/></c></b><x><y><z><w>".utf8), limit: limit))
        // Siblings never add up.
        let wide = String(repeating: "<a><b></b></a>", count: 10_000)
        XCTAssertNoThrow(try UntrustedXML.checkDepth(of: Data(wide.utf8), limit: limit))
    }
}
