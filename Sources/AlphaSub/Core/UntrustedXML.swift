import Foundation

/// The one way to parse XML that came from outside the app: a subtitle file,
/// a DCP's ASSETMAP / PKL / CPL, a KDM, a key digest.
///
/// `XMLDocument(…, options: [])` is libxml2 with its defaults, and those
/// defaults were the hole (security review 2026-12-01, M1 / DCP-H1):
///
/// - an external entity `<!ENTITY x SYSTEM "file:///…/DCPSigner/leaf.key">`
///   was loaded, and its text landed in the parsed document — and from there
///   in a rewritten CPL, a KDM title, a QC report, a project file;
/// - a nested internal entity ("billion laughs") expanded 508 bytes into
///   10⁹ characters in a couple of seconds, with or without
///   `.nodeLoadExternalEntitiesNever`, because that option stops loading and
///   not expansion.
///
/// None of the formats this app reads needs a DTD, so the loader refuses one
/// before libxml2 ever sees the bytes, and parses with external entities
/// switched off as a second wall. The one DOCTYPE allowed is the bare
/// `<!DOCTYPE name>` Final Cut and Premiere write at the top of every xmeml
/// and fcpxml: no internal subset, no SYSTEM or PUBLIC identifier, so nothing
/// to declare and nothing to fetch.
///
/// Files are read into `Data` first and parsed from bytes, never from a URL:
/// a document parsed from its URL resolves relative entity paths against its
/// own folder, which is exactly what turned a crafted CPL into a reader of the
/// keys beside it.
public enum UntrustedXML {

    public enum Refusal: LocalizedError, Equatable {
        /// A DOCTYPE with an internal subset or an external identifier.
        case documentTypeDeclaration
        /// An entity declaration anywhere in the document.
        case entityDeclaration
        /// An encoding the byte check cannot see through (UTF-7, EBCDIC…).
        case unsupportedEncoding(String)
        /// Text that could not be decoded to check it.
        case undecodable
        /// Elements nested deeper than `maxDepth`.
        case nestedTooDeep

        public var errorDescription: String? {
            switch self {
            case .documentTypeDeclaration:
                return "The XML document declares a DTD, which is not accepted from a file."
            case .entityDeclaration:
                return "The XML document declares entities, which are not accepted from a file."
            case .unsupportedEncoding(let name):
                return "The XML document uses an encoding that is not accepted (\(name))."
            case .undecodable:
                return "The XML document's text could not be decoded."
            case .nestedTooDeep:
                return "The XML document nests its elements too deeply."
            }
        }
    }

    /// Options every untrusted parse gets, whatever the caller adds.
    public static let requiredOptions: XMLNode.Options = [.nodeLoadExternalEntitiesNever]

    // MARK: Parsing

    /// Parses `data` after `check(_:)` has accepted it.
    public static func document(data: Data, options: XMLNode.Options = []) throws -> XMLDocument {
        try check(data)
        return try XMLDocument(data: data, options: options.union(requiredOptions))
    }

    /// Reads the file into memory and parses the bytes — never the URL, so
    /// nothing in the document is resolved relative to where it lives.
    public static func document(contentsOf url: URL, options: XMLNode.Options = []) throws -> XMLDocument {
        try document(data: Data(contentsOf: url), options: options)
    }

    /// For importers that decode the text themselves (UTF-8, then Latin-1)
    /// before parsing: checks the text, then parses it the way they always did.
    public static func document(xmlString: String, options: XMLNode.Options = []) throws -> XMLDocument {
        try check(text: xmlString)
        return try XMLDocument(xmlString: xmlString, options: options.union(requiredOptions))
    }

    // MARK: The check

    /// Throws when `data` declares a DTD (other than a bare `<!DOCTYPE name>`)
    /// or an entity, or is in an encoding whose bytes do not show those
    /// declarations as plain ASCII.
    public static func check(_ data: Data) throws {
        let bytes = [UInt8](data.prefix(4))
        func starts(_ prefix: [UInt8]) -> Bool { bytes.starts(with: prefix) }

        // UTF-32 and UTF-16 (with or without a byte-order mark) hide the
        // ASCII of "<!ENTITY" between zero bytes: decode, then check the text.
        let wide: String.Encoding?
        if starts([0x00, 0x00, 0xFE, 0xFF]) || starts([0x00, 0x00, 0x00, 0x3C]) {
            wide = .utf32BigEndian
        } else if starts([0xFF, 0xFE, 0x00, 0x00]) || starts([0x3C, 0x00, 0x00, 0x00]) {
            wide = .utf32LittleEndian
        } else if starts([0xFE, 0xFF]) || starts([0x00, 0x3C]) {
            wide = .utf16BigEndian
        } else if starts([0xFF, 0xFE]) || starts([0x3C, 0x00]) {
            wide = .utf16LittleEndian
        } else {
            wide = nil
        }
        if let wide {
            var body = data
            // String(data:encoding:) with an explicit byte order keeps a BOM
            // as U+FEFF; harmless to the search, but drop it for tidiness.
            if starts([0xFE, 0xFF]) || starts([0xFF, 0xFE]) {
                body = data.dropFirst(wide == .utf16BigEndian || wide == .utf16LittleEndian ? 2 : 4)
            }
            guard let text = String(data: body, encoding: wide) else { throw Refusal.undecodable }
            try check(text: text, detected: wide)
            return
        }

        // Anything else is read by libxml2 as an ASCII-compatible encoding
        // until its declaration says otherwise; the declaration is checked
        // below, so the bytes ARE the text as far as markup goes. A document
        // must open with "<" (after a UTF-8 mark and blanks); one that does
        // not is either not XML or EBCDIC, which libxml2 can also detect and
        // in which "<!ENTITY" is not those bytes.
        var first = data.startIndex
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { first += 3 }
        while first < data.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(data[first]) { first += 1 }
        guard first == data.endIndex || data[first] == UInt8(ascii: "<") else {
            throw Refusal.undecodable
        }
        try checkDeclaredEncoding(of: data, detected: nil)
        if data.range(of: Data("<!ENTITY".utf8)) != nil { throw Refusal.entityDeclaration }
        try checkDoctypes(in: data)
        try checkDepth(of: data)
    }

    /// The same check for text already decoded by the caller.
    public static func check(text: String) throws {
        try check(text: text, detected: nil)
    }

    private static func check(text: String, detected: String.Encoding?) throws {
        let utf8 = Data(text.utf8)
        try checkDeclaredEncoding(of: utf8, detected: detected)
        if utf8.range(of: Data("<!ENTITY".utf8)) != nil { throw Refusal.entityDeclaration }
        try checkDoctypes(in: utf8)
        try checkDepth(of: utf8)
    }

    /// The deepest element nesting accepted. Every reader of a parsed
    /// document walks it recursively — TTML's text collection, the DCP
    /// importers' element search — and 100 000 nested elements overflowed the
    /// stack (security review 2026-12-02, L-1). Real documents nest a few
    /// dozen levels at most: a CPL about ten, an FCPXML with nested spines a
    /// few dozen.
    public static let maxDepth = 256

    private enum Markup {
        static let commentOpen = Array("<!--".utf8), commentClose = Array("-->".utf8)
        static let cdataOpen = Array("<![CDATA[".utf8), cdataClose = Array("]]>".utf8)
        static let piOpen = Array("<?".utf8), piClose = Array("?>".utf8)
        static let declOpen = Array("<!".utf8), tagClose = Array(">".utf8)
    }

    /// Throws `nestedTooDeep` when elements nest past `limit`. One pass over
    /// the bytes of an ASCII-transparent document: comments, CDATA,
    /// processing instructions and declarations are skipped, quoted attribute
    /// values may hold `>`, and `<x/>` opens nothing.
    public static func checkDepth(of data: Data, limit: Int = maxDepth) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self)
            let n = b.count
            let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), slash = UInt8(ascii: "/")
            func starts(_ i: Int, _ t: [UInt8]) -> Bool {
                guard i + t.count <= n else { return false }
                for k in 0..<t.count where b[i + k] != t[k] { return false }
                return true
            }
            /// Index just past the next `t` at or after `i`, or `n`.
            func skip(from i: Int, past t: [UInt8]) -> Int {
                var j = i
                while j + t.count <= n {
                    if b[j] == t[0], starts(j, t) { return j + t.count }
                    j += 1
                }
                return n
            }
            var depth = 0
            var i = 0
            while i < n {
                guard b[i] == lt else { i += 1; continue }
                if starts(i, Markup.commentOpen) { i = skip(from: i + 4, past: Markup.commentClose); continue }
                if starts(i, Markup.cdataOpen) { i = skip(from: i + 9, past: Markup.cdataClose); continue }
                if starts(i, Markup.piOpen) { i = skip(from: i + 2, past: Markup.piClose); continue }
                if starts(i, Markup.declOpen) { i = skip(from: i + 2, past: Markup.tagClose); continue }
                if i + 1 < n, b[i + 1] == slash {
                    depth = max(0, depth - 1)
                    i = skip(from: i + 2, past: Markup.tagClose)
                    continue
                }
                // A start tag: find its end outside quoted values.
                var j = i + 1
                var quote: UInt8 = 0
                var previous: UInt8 = 0
                while j < n {
                    let c = b[j]
                    if quote != 0 {
                        if c == quote { quote = 0 }
                    } else if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") {
                        quote = c
                    } else if c == gt {
                        break
                    } else if c != 0x20, c != 0x09, c != 0x0A, c != 0x0D {
                        previous = c
                    }
                    j += 1
                }
                if previous != slash {
                    depth += 1
                    if depth > limit { throw Refusal.nestedTooDeep }
                }
                i = j + 1
            }
        }
    }

    /// Every `<!DOCTYPE` must be the bare form `<!DOCTYPE name>`.
    private static func checkDoctypes(in data: Data) throws {
        let marker = Data("<!DOCTYPE".utf8)
        var searchFrom = data.startIndex
        var seen = 0
        while let hit = data.range(of: marker, in: searchFrom..<data.endIndex) {
            seen += 1
            guard seen == 1,
                  let close = data[hit.upperBound...].firstIndex(of: UInt8(ascii: ">"))
            else { throw Refusal.documentTypeDeclaration }
            let inner = data[hit.upperBound..<close]
            guard isBareDoctypeName(inner) else { throw Refusal.documentTypeDeclaration }
            searchFrom = close
        }
    }

    /// Whitespace, one XML name, optional whitespace — nothing else.
    private static func isBareDoctypeName(_ inner: Data) -> Bool {
        func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D }
        func isNameByte(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39)
                || b == UInt8(ascii: "_") || b == UInt8(ascii: ":")
                || b == UInt8(ascii: ".") || b == UInt8(ascii: "-")
        }
        var i = inner.startIndex
        guard i < inner.endIndex, isSpace(inner[i]) else { return false }
        while i < inner.endIndex, isSpace(inner[i]) { i = inner.index(after: i) }
        let nameStart = i
        while i < inner.endIndex, isNameByte(inner[i]) { i = inner.index(after: i) }
        guard i > nameStart else { return false }
        while i < inner.endIndex, isSpace(inner[i]) { i = inner.index(after: i) }
        return i == inner.endIndex
    }

    /// Encodings in which every ASCII character of markup is its own ASCII
    /// byte, so the byte search above sees what the parser sees. UTF-7 is the
    /// reason this list exists: `<+ACE-DOCTYPE` is `<!DOCTYPE` to a parser
    /// and not to a byte search. EBCDIC is the other.
    private static let asciiTransparentEncodings: Set<String> = [
        "utf-8", "utf8", "us-ascii", "ascii",
        "iso-8859-1", "iso-8859-2", "iso-8859-3", "iso-8859-4", "iso-8859-5",
        "iso-8859-6", "iso-8859-7", "iso-8859-8", "iso-8859-9", "iso-8859-10",
        "iso-8859-11", "iso-8859-13", "iso-8859-14", "iso-8859-15", "iso-8859-16",
        "iso8859-1", "iso8859-15", "latin1", "latin-1", "l1",
        "windows-1250", "windows-1251", "windows-1252", "windows-1253", "windows-1254",
        "windows-1255", "windows-1256", "windows-1257", "windows-1258",
        "cp1250", "cp1251", "cp1252", "cp1253", "cp1254", "cp1255", "cp1256",
        "cp1257", "cp1258", "macintosh", "macroman", "x-mac-roman",
        "koi8-r", "koi8-u",
        "shift_jis", "shift-jis", "sjis", "windows-31j", "cp932", "ms932",
        "euc-jp", "euc-kr", "euc-cn", "gb2312", "gbk", "gb18030", "big5", "big5-hkscs",
        "cp949", "cp936", "cp950", "tis-620", "windows-874",
    ]

    /// What a document whose bytes were detected as UTF-16 or UTF-32 may
    /// declare: that same encoding, and for UTF-16 also "UTF-8".
    ///
    /// The declaration is not a formality. libxml2 detects UTF-16 from the
    /// first bytes, reads the declaration, and — when it names any other
    /// encoding it knows — SWITCHES to it for the rest of the input. A file
    /// that opens with a UTF-16 byte-order mark and a UTF-16 declaration
    /// saying `encoding="ISO-8859-1"`, followed by plain ASCII, was decoded
    /// whole as UTF-16 by this check (the ASCII tail reads as CJK, no
    /// "<!ENTITY" in sight) and parsed as Latin-1 by libxml2, DOCTYPE and
    /// entities included: 516 bytes became 10^8 characters (review of the
    /// M1 fix, 2026-12-01). The names below are the ones libxml2 does not
    /// switch on: "UTF-16" and "UTF-8" are left as detected, and an explicit
    /// byte order is accepted only when it is the one the bytes are in.
    private static func declarationsAgreeing(with detected: String.Encoding) -> Set<String> {
        switch detected {
        case .utf16LittleEndian: return ["utf-16", "utf16", "utf-16le", "utf-8", "utf8"]
        case .utf16BigEndian:    return ["utf-16", "utf16", "utf-16be", "utf-8", "utf8"]
        case .utf32LittleEndian: return ["utf-32", "utf32", "ucs-4", "ucs4", "utf-32le"]
        case .utf32BigEndian:    return ["utf-32", "utf32", "ucs-4", "ucs4", "utf-32be"]
        default:                 return []
        }
    }

    /// Refuses a declared encoding that is not ASCII-transparent (bytes read
    /// as they are, `detected` nil) or that disagrees with the UTF-16/32 the
    /// bytes were detected and checked as.
    private static func checkDeclaredEncoding(of data: Data, detected: String.Encoding?) throws {
        guard let name = try declaredEncoding(in: data) else { return }
        let key = name.lowercased()
        let accepted = detected.map(declarationsAgreeing(with:)) ?? asciiTransparentEncodings
        guard accepted.contains(key) else { throw Refusal.unsupportedEncoding(name) }
    }

    /// The `encoding="…"` of a leading XML declaration, if any. A declaration
    /// that does not end within its first 4 KB is refused rather than read
    /// past: padding it out is how an encoding would slip by a short look.
    static func declaredEncoding(in data: Data) throws -> String? {
        var bytes = data.prefix(4096)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard bytes.starts(with: Array("<?xml".utf8)) else { return nil }
        guard let text = String(data: bytes, encoding: .isoLatin1),
              let end = text.range(of: "?>") else { throw Refusal.undecodable }
        let declaration = text[..<end.lowerBound]
        guard let attribute = declaration.range(of: "encoding") else { return nil }
        var rest = declaration[attribute.upperBound...].drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        guard rest.first == "=" else { return nil }
        rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
        guard let quote = rest.first, quote == "\"" || quote == "'" else { return nil }
        let value = rest.dropFirst().prefix { $0 != quote }
        return String(value)
    }
}
