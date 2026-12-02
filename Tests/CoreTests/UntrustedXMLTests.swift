import XCTest
@testable import AlphaSubCore

/// The untrusted-XML loader (security review 2026-12-01, M1 / DCP-H1).
///
/// Both payloads below were confirmed against `XMLDocument(…, options: [])`
/// on macOS 27.2: the external entity returned the file's text into the
/// document, and the nested entity expanded to 10⁸ characters.
///
/// TEST SAFETY. These tests exist to catch the guard being weakened, and a
/// weakened guard hands the payload to libxml2. The original bomb (eight
/// levels, 10⁸ characters from a few hundred bytes) then expands for
/// gigabytes and hangs CI instead of failing it. So:
///
/// - a document that can reach a parser carries `safeBombLevels` levels
///   (10⁴ characters at most): the guard refuses an entity declaration whatever
///   its size, so the shape is what is under test, and a regression fails
///   the assertion in milliseconds;
/// - the original, full-size payload (`originalBombLevels`) is only ever given
///   to `UntrustedXML.check`, which scans bytes and never parses;
/// - `testTheGuardAloneStopsABombTheParserWouldExpand` proves the small bomb
///   is a real one: the parser, given it without the guard, does expand it.
///
/// Run these serially (plain `swift test --filter UntrustedXML`, no
/// `--parallel`), so a regression is one clear failure and not several
/// processes expanding at once.
final class UntrustedXMLTests: XCTestCase {

    private var dir: URL!
    private var secret: URL!
    static let secretText = "SECRET-KEY-MATERIAL-1234"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("untrusted-xml-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        secret = dir.appendingPathComponent("leaf.key")
        try Data(Self.secretText.utf8).write(to: secret)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// `<root>&x;</root>` with `x` a SYSTEM entity naming `file`.
    static func externalEntityXML(root: String = "tt", file: URL) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE \(root) [ <!ENTITY x SYSTEM "\(file.absoluteString)"> ]>
        <\(root)><p>before &x; after</p></\(root)>
        """
    }

    /// What a document that may reach a parser carries: three levels of ten,
    /// 10⁴ characters when expanded.
    static let safeBombLevels = 3
    /// The original payload: eight levels of ten, 10⁸ characters from a few
    /// hundred bytes. Feed it to `UntrustedXML.check` only — never to a parser.
    static let originalBombLevels = 8

    /// `levels` levels of ten: 10^(levels + 1) characters from a few hundred
    /// bytes. The default is the safe one; see the note on the class.
    static func entityBombXML(root: String = "tt", levels: Int = safeBombLevels) -> String {
        var s = "<?xml version=\"1.0\"?><!DOCTYPE \(root) [<!ENTITY a \"aaaaaaaaaa\">"
        var previous = "a"
        for i in 1...levels {
            s += "<!ENTITY b\(i) \"" + String(repeating: "&\(previous);", count: 10) + "\">"
            previous = "b\(i)"
        }
        return s + "]><\(root)><p>&\(previous);</p></\(root)>"
    }

    func testExternalFileEntityIsRefusedFromDataStringAndFile() throws {
        let xml = Self.externalEntityXML(file: secret)
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(xml.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
        XCTAssertThrowsError(try UntrustedXML.document(xmlString: xml))
        let file = dir.appendingPathComponent("crafted.xml")
        try Data(xml.utf8).write(to: file)
        XCTAssertThrowsError(try UntrustedXML.document(contentsOf: file))
    }

    func testRelativeEntityBesideTheFileIsRefused() throws {
        // A document parsed from its URL used to resolve "leaf.key" against
        // its own folder; it is now read as bytes and refused before that.
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE r [ <!ENTITY k SYSTEM "leaf.key"> ]><r>&k;</r>
        """
        let file = dir.appendingPathComponent("CPL.xml")
        try Data(xml.utf8).write(to: file)
        XCTAssertThrowsError(try UntrustedXML.document(contentsOf: file))
    }

    /// Refused by the guard itself (`entityDeclaration`), not by some later
    /// failure — the payload is the small one, so a regression is an ordinary
    /// failed assertion here and not an expansion.
    func testNestedEntityBombIsRefusedBeforeExpansion() throws {
        let xml = Self.entityBombXML()
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(xml.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
        XCTAssertThrowsError(try UntrustedXML.document(xmlString: xml)) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
        let file = dir.appendingPathComponent("bomb.xml")
        try Data(xml.utf8).write(to: file)
        XCTAssertThrowsError(try UntrustedXML.document(contentsOf: file)) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
    }

    /// The original payload, the one that expands to 10⁸ characters, is
    /// refused by the byte check alone: nothing here parses it, so this test
    /// is cheap whether or not the guard still works.
    func testTheOriginalFullSizeBombIsRefusedByTheByteCheckWithoutParsing() {
        let xml = Self.entityBombXML(levels: Self.originalBombLevels)
        XCTAssertLessThan(xml.utf8.count, 2_000, "a few hundred bytes of markup")
        XCTAssertThrowsError(try UntrustedXML.check(Data(xml.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
        XCTAssertThrowsError(try UntrustedXML.check(text: xml)) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
    }

    /// The one test that proves the guard is what stops a bomb: the small
    /// payload IS a bomb (given straight to the parser, with the options the
    /// guard adds, it expands), and `UntrustedXML.document` refuses it all the
    /// same, before the parser sees it.
    func testTheGuardAloneStopsABombTheParserWouldExpand() throws {
        let xml = Self.entityBombXML()
        let unguarded = try XMLDocument(data: Data(xml.utf8), options: UntrustedXML.requiredOptions)
        let expandedCharacters = unguarded.rootElement()?.stringValue?.count ?? 0
        XCTAssertGreaterThanOrEqual(expandedCharacters, 10_000,
                                    "the parser alone expands this payload: the entity guard is the only wall")
        XCTAssertGreaterThan(expandedCharacters, xml.utf8.count * 20, "amplification, not a long document")
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(xml.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .entityDeclaration)
        }
    }

    func testExternalDTDIsRefused() {
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE r SYSTEM "http://example.invalid/evil.dtd"><r/>
        """
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(xml.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .documentTypeDeclaration)
        }
        let publicID = """
        <!DOCTYPE r PUBLIC "-//X//Y" "file:///etc/passwd"><r/>
        """
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(publicID.utf8)))
    }

    /// Premiere and Final Cut write `<!DOCTYPE xmeml>` / `<!DOCTYPE fcpxml>`
    /// at the top of every file: refusing that would refuse their exports.
    func testBareDoctypeOfXmemlAndFcpxmlStillParses() throws {
        for root in ["xmeml", "fcpxml"] {
            let xml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE \(root)>
            <\(root) version="5"><sequence/></\(root)>
            """
            let doc = try UntrustedXML.document(data: Data(xml.utf8))
            XCTAssertEqual(doc.rootElement()?.name, root)
            XCTAssertNoThrow(try UntrustedXML.document(xmlString: xml))
        }
        // …but only one of them.
        let twice = "<!DOCTYPE a><!DOCTYPE a><a/>"
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(twice.utf8)))
    }

    func testUTF16EntityIsSeenThroughTheZeroBytes() throws {
        let xml = Self.externalEntityXML(file: secret)
            .replacingOccurrences(of: "UTF-8", with: "UTF-16")
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf16,
                         .utf32LittleEndian, .utf32BigEndian] {
            let data = try XCTUnwrap(xml.data(using: encoding))
            XCTAssertThrowsError(try UntrustedXML.document(data: data), "\(encoding)")
        }
        // A plain UTF-16 document with a BOM still reads.
        let plain = "<?xml version=\"1.0\" encoding=\"UTF-16\"?><r>é</r>"
        let doc = try UntrustedXML.document(data: try XCTUnwrap(plain.data(using: .utf16)))
        XCTAssertEqual(doc.rootElement()?.stringValue, "é")
    }

    /// In UTF-7, `+ACE-` is "!" — `<+ACE-ENTITY` is invisible to a byte search.
    func testEncodingsThatHideMarkupAreRefused() {
        let utf7 = """
        <?xml version="1.0" encoding="UTF-7"?>
        <!DOCTYPE r [ <+ACE-ENTITY x SYSTEM "file:///etc/passwd"> ]><r>&x;</r>
        """
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(utf7.utf8))) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .unsupportedEncoding("UTF-7"))
        }
        XCTAssertThrowsError(try UntrustedXML.document(xmlString: utf7))
        // EBCDIC "<?xm" — libxml2 can detect it; the check cannot read it.
        XCTAssertThrowsError(try UntrustedXML.document(data: Data([0x4C, 0x6F, 0xA7, 0x94, 0x40])))
        // A declaration padded past where a short look would stop.
        let padded = "<?xml version=\"1.0\"" + String(repeating: " ", count: 5000)
            + "encoding=\"UTF-7\"?><r/>"
        XCTAssertThrowsError(try UntrustedXML.document(data: Data(padded.utf8)))
    }

    func testOrdinaryDocumentsStillParse() throws {
        let xml = """
        <?xml version="1.0" encoding="ISO-8859-1"?>
        <!-- a comment --><r a="1"><b>text &amp; &lt;more&gt;</b></r>
        """
        let doc = try UntrustedXML.document(data: try XCTUnwrap(xml.data(using: .isoLatin1)))
        XCTAssertEqual(doc.rootElement()?.stringValue, "text & <more>")
        let bom = Data([0xEF, 0xBB, 0xBF]) + Data("\n  <r/>".utf8)
        XCTAssertNoThrow(try UntrustedXML.document(data: bom))
        XCTAssertEqual(try UntrustedXML.declaredEncoding(in: Data(xml.utf8)), "ISO-8859-1")
    }

    // MARK: A declaration that changes the encoding mid-file (review, 2026-12-01)

    /// A UTF-16 head — byte-order mark and declaration — followed by `tail`
    /// as raw bytes, padded to a whole number of UTF-16 code units.
    private static func switched(bom: [UInt8], _ encoding: String.Encoding, declaring name: String,
                                 padTo headBytes: Int = 0, tail: Data) -> Data {
        var declaration = "<?xml version=\"1.0\" encoding=\"\(name)\""
        var head = Data(bom) + (declaration + "?>\n").data(using: encoding)!
        if headBytes > head.count {
            declaration += String(repeating: " ", count: (headBytes - head.count) / 2)
            head = Data(bom) + (declaration + "?>\n").data(using: encoding)!
        }
        var rest = tail
        if rest.count % 2 == 1 { rest.append(0x20) }
        return head + rest
    }

    private static let entityTail = "<!DOCTYPE r [<!ENTITY a \"EXPANDED\">]><r>&a;</r>"

    /// libxml2 detects UTF-16, reads the declaration, and switches to the
    /// encoding it names for the rest of the input. Decoded whole as UTF-16
    /// the ASCII tail is CJK text with no "<!ENTITY" in it, so the check
    /// passed and the parser expanded the entity: 516 bytes → 10⁸ characters.
    func testAUTF16DeclarationCannotHandTheRestOfTheFileToAnotherEncoding() {
        let tail = Data(Self.entityTail.utf8)
        for (bom, encoding) in [([UInt8](arrayLiteral: 0xFF, 0xFE), String.Encoding.utf16LittleEndian),
                                ([0xFE, 0xFF], .utf16BigEndian)] {
            for name in ["ISO-8859-1", "US-ASCII", "windows-1252", "macintosh", "Shift_JIS", "UTF-7"] {
                let data = Self.switched(bom: bom, encoding, declaring: name, tail: tail)
                XCTAssertThrowsError(try UntrustedXML.document(data: data), "\(name) \(encoding)") {
                    XCTAssertEqual($0 as? UntrustedXML.Refusal, .unsupportedEncoding(name))
                }
            }
        }
        // A byte order the bytes are not in is another encoding too.
        let swapped = Self.switched(bom: [0xFF, 0xFE], .utf16LittleEndian, declaring: "UTF-16BE",
                                    tail: Self.entityTail.data(using: .utf16BigEndian)!)
        XCTAssertThrowsError(try UntrustedXML.document(data: swapped)) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .unsupportedEncoding("UTF-16BE"))
        }
        // The nested bomb through the same door (the small one: see the note on
        // the class), refused by the encoding check before any expansion.
        let bomb = Self.switched(bom: [0xFF, 0xFE], .utf16LittleEndian, declaring: "ISO-8859-1",
                                 tail: Data(Self.entityBombXML().dropFirst("<?xml version=\"1.0\"?>".count).utf8))
        XCTAssertThrowsError(try UntrustedXML.document(data: bomb)) {
            XCTAssertEqual($0 as? UntrustedXML.Refusal, .unsupportedEncoding("ISO-8859-1"))
        }
    }

    /// The rule behind the test above, whatever libxml2 this runs against:
    /// no document the check accepts makes the parser expand an entity.
    func testNothingTheCheckAcceptsExpandsAnEntity() {
        let heads: [([UInt8], String.Encoding)] = [([0xFF, 0xFE], .utf16LittleEndian), ([0xFE, 0xFF], .utf16BigEndian),
                                                   ([], .utf16LittleEndian), ([], .utf16BigEndian)]
        let tails: [(String, Data)] = [("ASCII", Data(Self.entityTail.utf8)),
                                       ("UTF-16LE", Self.entityTail.data(using: .utf16LittleEndian)!),
                                       ("UTF-16BE", Self.entityTail.data(using: .utf16BigEndian)!)]
        for (bom, encoding) in heads {
            for name in ["UTF-8", "UTF-16", "UTF-16LE", "UTF-16BE", "ISO-8859-1", "US-ASCII", "UCS-2", "UTF-32"] {
                for headBytes in [0, 180] {
                    for (tailName, tail) in tails {
                        let data = Self.switched(bom: bom, encoding, declaring: name,
                                                 padTo: headBytes, tail: tail)
                        guard (try? UntrustedXML.check(data)) != nil else { continue }
                        let parsed = try? XMLDocument(data: data, options: UntrustedXML.requiredOptions)
                        XCTAssertNotEqual(parsed?.rootElement()?.stringValue, "EXPANDED",
                                          "\(bom) \(encoding) declares \(name), head \(headBytes), \(tailName) tail")
                    }
                }
            }
        }
    }

    /// What real UTF-16 files declare goes on reading: "UTF-16", their own
    /// byte order, and the "UTF-8" a Windows editor leaves behind when it
    /// re-saves a UTF-8 file as Unicode (libxml2 keeps what it detected).
    func testHonestUTF16DeclarationsStillRead() throws {
        for (bom, encoding, name) in [([UInt8](arrayLiteral: 0xFF, 0xFE), String.Encoding.utf16LittleEndian, "UTF-16"),
                                      ([0xFE, 0xFF], .utf16BigEndian, "UTF-16"),
                                      ([0xFF, 0xFE], .utf16LittleEndian, "utf-16le"),
                                      ([0xFE, 0xFF], .utf16BigEndian, "UTF-16BE"),
                                      ([], .utf16LittleEndian, "UTF-16LE"),
                                      ([0xFF, 0xFE], .utf16LittleEndian, "UTF-8")] {
            let data = Data(bom) + "<?xml version=\"1.0\" encoding=\"\(name)\"?><r>é ok</r>".data(using: encoding)!
            let doc = try UntrustedXML.document(data: data)
            XCTAssertEqual(doc.rootElement()?.stringValue, "é ok", "\(name) \(encoding)")
        }
    }
}
