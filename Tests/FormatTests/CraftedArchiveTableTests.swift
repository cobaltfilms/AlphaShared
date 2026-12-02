import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Binary property lists whose own tables lie, fed to the `.mvtt` shape check
/// and importer (security review 2026-12-02, L-1, second re-review). Each is
/// written byte by byte here, the way a crafted file would be.
final class CraftedArchiveTableTests: XCTestCase {

    private func be(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64(n - 1 - $0))) } }
    private func string(_ s: String) -> [UInt8] {
        let b = Array(s.utf8)
        return (b.count < 15 ? [0x50 | UInt8(b.count)] : [0x5F, 0x10, UInt8(b.count)]) + b
    }
    /// A container marker with its count, in the long form past 14.
    private func count(_ marker: UInt8, _ n: Int) -> [UInt8] {
        n < 15 ? [marker | UInt8(n)] : [marker | 0x0F, 0x13] + be(UInt64(n), 8)
    }

    /// `bplist00`, the objects, an offset table (`offsets` overrides where
    /// each table entry points), and the trailer.
    private func plist(_ objects: [[UInt8]], top: Int = 0, refSize: Int = 1, extraEntries: Int = 0) -> Data {
        var body = Array("bplist00".utf8)
        var offsets: [Int] = []
        for o in objects { offsets.append(body.count); body += o }
        // Further table entries all pointing at the last object.
        offsets += Array(repeating: offsets.last ?? 8, count: extraEntries)
        let table = offsets.flatMap { be(UInt64($0), 4) }
        let trailer = [UInt8](repeating: 0, count: 6) + [4, UInt8(refSize)]
            + be(UInt64(offsets.count), 8) + be(UInt64(top), 8) + be(UInt64(body.count), 8)
        return Data(body + table + trailer)
    }

    private func refused(_ data: Data, within seconds: TimeInterval = 2,
                         file: StaticString = #filePath, line: UInt = #line) {
        let started = Date()
        XCTAssertThrowsError(try KeyedArchiveShape.check(binary: data), file: file, line: line)
        XCTAssertThrowsError(try AnnotationEditImporter.import(data, options: nil), file: file, line: line)
        XCTAssertLessThan(Date().timeIntervalSince(started), seconds, file: file, line: line)
    }

    /// A root dictionary stating 2^63 − 1 pairs: doubling the count to get
    /// its references overflowed, before any bounds check (79 bytes).
    func testAHugeDictionaryCountIsRefusedNotDoubled() {
        refused(plist([[0xDF, 0x13] + be(UInt64(Int.max), 8)]))
        // The same for an array, a set, and a string's length.
        refused(plist([[0xAF, 0x13] + be(UInt64(Int.max), 8)]))
        refused(plist([[0xCF, 0x13] + be(UInt64.max, 8)]))
        refused(plist([[0xD1, 1, 1], [0x5F, 0x13] + be(UInt64(Int.max), 8)]))
        // An int marker claiming 2^15 bytes of count.
        refused(plist([[0xDF, 0x1F]]))
    }

    /// A root listing `$objects` a thousand times, each naming the same
    /// 100 000-entry array: the check read the array again for every key
    /// (105 s for 204 KB at twice the size), and the plist parser builds it
    /// again for every key too (19 s and 3 GB). Only the first key is read,
    /// and what the parser would build is bounded.
    func testARepeatedObjectsKeyIsReadOnce() {
        let pairs = 1_000, entries = 100_000
        let root = count(0xD0, pairs) + [UInt8](repeating: 1, count: pairs) + [UInt8](repeating: 2, count: pairs)
        let list = count(0xA0, entries) + [UInt8](repeating: 1, count: entries)
        refused(plist([root, string("$objects"), list]), within: 1)
    }

    /// The same array under a few keys is fine: each copy is counted.
    func testASharedContainerIsCountedPerReference() throws {
        let entries = 1_000
        let root = count(0xD0, 3) + [1, 3, 4] + [2, 2, 2]
        let list = count(0xA0, entries) + [UInt8](repeating: 1, count: entries)
        XCTAssertNoThrow(try KeyedArchiveShape.check(binary: plist([root, string("$objects"), list, string("a"), string("b")])))
    }

    /// Hundreds of table entries pointing at one 100 000-entry array: each
    /// was a node of its own, its list read again (2 000 took two minutes).
    /// No writer shares one container between table entries, so that is
    /// refused at the second; every reference read is also charged to one
    /// budget.
    func testTableEntriesSharingOneContainerAreRefused() {
        let shared = 200, entries = 100_000
        // 0 root {"$objects": 2}, 1 "$objects", 2 the listing of objects
        // 4…, 3 a leaf, 4… the shared array (its table entries repeated).
        let refSize = 3
        func ref(_ i: Int) -> [UInt8] { be(UInt64(i), refSize) }
        let total = 5 + shared
        let root: [UInt8] = [0xD1] + ref(1) + ref(2)
        let listing = count(0xA0, total - 4) + (4..<total).flatMap(ref)
        let array = count(0xA0, entries) + Array((0..<entries).map { _ in ref(3) }.joined())
        refused(plist([root, string("$objects"), listing, string("x"), array], refSize: refSize, extraEntries: shared), within: 1)
    }

    // MARK: Class names

    private func keyedArchive(_ objects: [Any], top: [String: Any]) throws -> Data {
        let root: [String: Any] = ["$archiver": "NSKeyedArchiver", "$version": 100_000, "$top": top, "$objects": objects]
        let xml = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
        let parsed = try PropertyListSerialization.propertyList(from: xml, format: nil)
        return try PropertyListSerialization.data(fromPropertyList: parsed, format: .binary, options: 0)
    }
    private func uid(_ n: Int) -> [String: Int] { ["CF$UID": n] }

    /// `$classes` holding a number: the unarchiver hands the list to its
    /// delegate, whose `[String]` parameter aborted the bridge (SIGABRT —
    /// nothing to catch; 293 bytes). The shape check refuses the list, and
    /// the delegate no longer bridges it, so neither is relied on alone.
    func testClassNamesThatAreNotStrings() throws {
        let data = try keyedArchive([
            "$null",
            ["$class": uid(2), "NS.objects": [uid(3)]],
            ["$classname": "NSArray", "$classes": ["NSArray", "NSObject"]],
            ["$class": uid(4)],
            ["$classname": "KaraokeEntry", "$classes": ["KaraokeEntry", 5] as [Any]],
        ], top: ["tracks": uid(1)])
        XCTAssertThrowsError(try KeyedArchiveShape.check(binary: data))
        XCTAssertThrowsError(try AnnotationEditImporter.import(data, options: nil))

        // The delegate on its own, past the shape check: no abort.
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
        unarchiver.requiresSecureCoding = true
        unarchiver.decodingFailurePolicy = .setErrorAndReturn
        let delegate = AEPlaceholderDelegate()
        unarchiver.delegate = delegate
        _ = unarchiver.decodeObject(of: [NSArray.self, AEPlaceholder.self], forKey: "tracks")
        unarchiver.finishDecoding()
    }

    /// An unknown class with proper names still becomes a placeholder: the
    /// delegate, now declared with Objective-C types, is still the one asked.
    func testAnUnknownClassStillBecomesAPlaceholder() throws {
        let data = try keyedArchive([
            "$null",
            ["$class": uid(2), "NS.objects": [uid(3)]],                                // 1 tracks
            ["$classname": "NSArray", "$classes": ["NSArray", "NSObject"]],            // 2
            ["$class": uid(4), "textBoxEntries": uid(5)],                              // 3
            ["$classname": "TrackEntry", "$classes": ["TrackEntry", "NSObject"]],      // 4
            ["$class": uid(2), "NS.objects": [uid(6)]],                                // 5
            ["$class": uid(7), "start": uid(8), "end": uid(9), "textEntry": uid(10), "person": uid(11)], // 6
            ["$classname": "TextBoxEntry", "$classes": ["TextBoxEntry", "NSObject"]],  // 7
            600, 1_200, "Hello",                                                       // 8, 9, 10
            ["$class": uid(12)],                                                       // 11
            ["$classname": "KaraokeEntry", "$classes": ["KaraokeEntry", "NSObject"]],  // 12
        ], top: ["tracks": uid(1)])
        let tracks = try AnnotationEditImporter.import(data, options: ImportOptions(targetFrameRate: .fps25))
        XCTAssertEqual(tracks.first?.subtitles.first?.plainText, "Hello")
    }

    /// The old ASCII plist form has no markup for the depth check to see,
    /// and its parser recurses too: only binary and XML are taken.
    func testOnlyBinaryAndXMLPropertyListsAreTaken() {
        let openStep = Data((String(repeating: "(", count: 50_000) + String(repeating: ")", count: 50_000)).utf8)
        XCTAssertThrowsError(try KeyedArchiveShape.checked(openStep))
        XCTAssertThrowsError(try AnnotationEditImporter.import(openStep, options: nil))
    }
}
