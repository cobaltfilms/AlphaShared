import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

/// Second pass on crafted imports (security review 2026-12-02, L-1
/// re-review): Unicode digits, deep nesting, archives that repeat or share
/// their contents, and MXF track IDs at their limits. Each input is built
/// here; each must end in an error or a bounded result, quickly.
final class CraftedImportShapeTests: XCTestCase {

    /// Runs `work` on a thread with a 512 KB stack — what a dispatch queue
    /// gives the app's import — and fails rather than hangs past `seconds`.
    private func onSmallStack(within seconds: TimeInterval = 10, _ work: @escaping () throws -> Void) {
        let done = expectation(description: "returned")
        let thread = Thread {
            do { try work() } catch { XCTFail("\(error)") }
            done.fulfill()
        }
        thread.stackSize = 512 << 10
        thread.start()
        wait(for: [done], timeout: seconds)
    }

    // MARK: Unicode digits

    /// "٠١" are digits to a Regex's `\d` and not to `Int(_:)`: a 34-byte
    /// SRT or WebVTT crashed the force unwrap that followed.
    func testArabicIndicDigitsInTimecodes() {
        let files: [(String, () throws -> [Track])] = [
            ("srt", { try SRTImporter.import(Data("1\n00:00:01,000 --> 00:00:٠٢,000\nx\n".utf8)) }),
            ("srt frames", { try SRTImporter.import(Data("1\n00:00:٠١:00 --> 00:00:02:00\nx\n".utf8)) }),
            ("vtt hours", { try WebVTTImporter.import(Data("WEBVTT\n\n00:٠٠:01.000 --> 00:00:03.000\nx\n".utf8)) }),
            ("vtt minutes", { try WebVTTImporter.import(Data("WEBVTT\n\n٠٠:01.000 --> 00:03.000\nx\n".utf8)) }),
        ]
        for (name, run) in files {
            if let tracks = try? run() {
                XCTAssertEqual(tracks.flatMap(\.subtitles).count, 0, name)
            }
        }
        XCTAssertEqual(try WebVTTImporter.import(Data("WEBVTT\n\n00:01.000 --> 00:03.000\nx\n".utf8))
            .first?.subtitles.count, 1, "ASCII digits still read")
    }

    // MARK: Deep XML

    private func ttml(depth: Int) -> Data {
        Data(("<?xml version=\"1.0\"?><tt xmlns=\"http://www.w3.org/ns/ttml\"><body><div>"
              + "<p begin=\"00:00:01.000\" end=\"00:00:02.000\">"
              + String(repeating: "<span>", count: depth) + "x" + String(repeating: "</span>", count: depth)
              + "</p></div></body></tt>").utf8)
    }

    /// TTML's text collection, and the DCP importers' element search, recurse
    /// once per level: 100 000 nested elements overflowed the stack.
    func testDeepXMLIsRefusedAndTheLimitIsSafeOnASmallStack() {
        for depth in [UntrustedXML.maxDepth, 100_000] {
            onSmallStack { XCTAssertThrowsError(try TTMLImporter.import(self.ttml(depth: depth)), "\(depth)") }
        }
        let inner = String(repeating: "<Font>", count: 100_000) + String(repeating: "</Font>", count: 100_000)
        let smpte = """
            <?xml version="1.0" encoding="UTF-8"?><SubtitleReel xmlns="http://www.smpte-ra.org/schemas/428-7/2010/DCST">\
            <Id>urn:uuid:11111111-2222-3333-4444-555555555555</Id><SubtitleList>\(inner)</SubtitleList></SubtitleReel>
            """
        let interop = "<?xml version=\"1.0\"?><DCSubtitle Version=\"1.0\">\(inner)</DCSubtitle>"
        onSmallStack {
            XCTAssertThrowsError(try DCPSMPTEImporter.import(Data(smpte.utf8)))
            XCTAssertThrowsError(try DCPInterOpImporter.import(Data(interop.utf8)))
        }
        // Just under the limit, the recursive walk still fits a 512 KB stack.
        onSmallStack {
            let tracks = try? TTMLImporter.import(self.ttml(depth: UntrustedXML.maxDepth - 8))
            XCTAssertEqual(tracks?.first?.subtitles.count, 1)
        }
    }

    // MARK: XLSX

    private func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    private func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }

    /// One entry name repeated through the whole directory, every copy
    /// pointing at a 1 MB stream that fails at its end: each was copied and
    /// inflated again — 15 minutes for a 4.8 MB file.
    func testARepeatedNameIsReadOnce() {
        // Sixteen stored, non-final blocks of 64 KB, then a block of the
        // reserved type: an error after 1 MB of output.
        var stream: [UInt8] = []
        for _ in 0..<16 { stream += [0x00] + le16(65_535) + le16(0xFFFF ^ 65_535) + [UInt8](repeating: 0, count: 65_535) }
        stream += [0x07]
        let name = Array("xl/worksheets/sheet1.xml".utf8)
        var zip = le32(0x0403_4B50) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0)
            + le32(stream.count) + le32(1 << 20) + le16(name.count) + le16(0) + name + stream
        let directory = zip.count
        let copies = 20_000
        let entry = le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(8) + le16(0) + le16(0) + le32(0)
            + le32(stream.count) + le32(1 << 20) + le16(name.count) + le16(0) + le16(0) + le16(0) + le16(0)
            + le32(0) + le32(0) + name
        for _ in 0..<copies { zip += entry }
        zip += le32(0x0605_4B50) + le16(0) + le16(0) + le16(copies & 0xFFFF) + le16(copies & 0xFFFF)
            + le32(zip.count - directory) + le32(directory) + le16(0)
        let started = Date()
        XCTAssertThrowsError(try XLSXImporter.import(Data(zip)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// A cell at column XFD on every row: rows used to be arrays as wide as
    /// their last cell, 270 KB each, so a 107 KB sheet took 1 GB.
    func testDenseRowsAreStoredSparsely() throws {
        var cells = "<row><c r=\"A1\"><v>n</v></c><c r=\"B1\"><v>in</v></c><c r=\"C1\"><v>out</v></c>"
            + "<c r=\"D1\"><v>text</v></c><c r=\"XFD1\"><v>z</v></c></row>"
        let rows = 4_000
        for r in 2...(rows + 1) {
            cells += "<row><c r=\"B\(r)\"><v>00:00:01:00</v></c><c r=\"C\(r)\"><v>00:00:02:00</v></c>"
                + "<c r=\"D\(r)\"><v>x</v></c><c r=\"XFD\(r)\"><v>z</v></c></row>"
        }
        let zip = try ZIPWriter.write([("xl/worksheets/sheet1.xml", Data("<worksheet><sheetData>\(cells)</sheetData></worksheet>".utf8))])
        let started = Date()
        XCTAssertEqual(try XLSXImporter.import(zip).first?.subtitles.count, rows)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }

    // MARK: Annotation Edit

    private func uid(_ n: Int) -> [String: Int] { ["CF$UID": n] }
    private func classInfo(_ name: String) -> [String: Any] { ["$classname": name, "$classes": [name, "NSObject"]] }

    /// A keyed archive in the binary form Annotation Edit writes: built as
    /// XML (where a UID is a `CF$UID` dictionary) and re-encoded.
    private func archive(_ objects: [Any], top: [String: Any]) throws -> Data {
        let root: [String: Any] = ["$archiver": "NSKeyedArchiver", "$version": 100_000, "$top": top, "$objects": objects]
        let xml = try PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
        let parsed = try PropertyListSerialization.propertyList(from: xml, format: nil)
        return try PropertyListSerialization.data(fromPropertyList: parsed, format: .binary, options: 0)
    }

    /// Arrays nested five thousand deep: the unarchiver recursed until the
    /// stack ran out (SIGSEGV — nothing to catch).
    func testDeeplyNestedArchiveIsRefused() throws {
        let depth = 5_000
        var objects: [Any] = ["$null", classInfo("NSArray")]
        for i in 0..<depth {
            objects.append(["$class": uid(1), "NS.objects": i < depth - 1 ? [uid(objects.count + 1)] : [Any]()])
        }
        let data = try archive(objects, top: ["tracks": uid(2)])
        onSmallStack {
            XCTAssertThrowsError(try AnnotationEditImporter.import(data, options: nil))
        }
        XCTAssertThrowsError(try KeyedArchiveShape.check(binary: data))
    }

    /// One cue referenced from one array 200 000 times, then from two arrays
    /// 60 000 times each: two minutes and 1.5 GB for a 3 MB file.
    func testSharedObjectsCannotMultiplyIntoCues() throws {
        func project(arrays: Int, references: Int) throws -> Data {
            var objects: [Any] = ["$null", classInfo("NSArray"), classInfo("TrackEntry"), classInfo("TextBoxEntry"),
                                  "x", 600, 1_200]
            let cue = objects.count
            objects.append(["$class": uid(3), "start": uid(5), "end": uid(6), "textEntry": uid(4)])
            var tracks: [Any] = []
            for _ in 0..<arrays {
                let list = objects.count
                objects.append(["$class": uid(1), "NS.objects": Array(repeating: uid(cue), count: references)])
                tracks.append(uid(objects.count))
                objects.append(["$class": uid(2), "textBoxEntries": uid(list)])
            }
            objects.append(["$class": uid(1), "NS.objects": tracks])
            return try archive(objects, top: ["tracks": uid(objects.count - 1)])
        }
        for (arrays, references) in [(1, 200_000), (2, 60_000)] {
            let data = try project(arrays: arrays, references: references)
            let started = Date()
            XCTAssertThrowsError(try AnnotationEditImporter.import(data, options: nil), "\(arrays) × \(references)")
            XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        }
        // A handful of references imports as before.
        XCTAssertEqual(try AnnotationEditImporter.import(project(arrays: 1, references: 3), options: nil)
            .first?.subtitles.count, 3)
    }

    // MARK: MXF caption embed

    /// The committed synthetic fixture with every TrackID rewritten: to
    /// 0xFFFFFFFF, whose + 1 overflowed, and to an empty property, which
    /// was read past its end.
    func testTrackIDsAtTheirLimits() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/prores_pcm_25fps.mxf")
        let original = [UInt8](try Data(contentsOf: fixture))
        let tag: [UInt8] = [0x48, 0x01, 0x00, 0x04]
        func rewritten(_ replacement: [UInt8]) -> [UInt8] {
            var b = original
            var i = 0, hits = 0
            while i + 8 <= b.count {
                if Array(b[i..<(i + 4)]) == tag { b.replaceSubrange(i..<(i + 8), with: replacement); hits += 1; i += 8 } else { i += 1 }
            }
            XCTAssertGreaterThan(hits, 0, "the fixture carries TrackID properties")
            return b
        }
        let track = Track(name: "t", language: "", subtitles: [Subtitle(
            startTime: Timecode(totalFrames: 12, frameRate: .fps25), endTime: Timecode(totalFrames: 18, frameRate: .fps25),
            textBlocks: [TextBlock(segments: [TextSegment(text: "x")])])], formatOrigin: nil, frameRate: .fps25)
        // TrackID 0xFFFFFFFF; then an empty TrackID followed by an empty
        // property of another tag, so the set keeps its length.
        for replacement in [tag + [0xFF, 0xFF, 0xFF, 0xFF], [0x48, 0x01, 0x00, 0x00, 0xFF, 0xFE, 0x00, 0x00]] {
            let source = FileManager.default.temporaryDirectory.appendingPathComponent("trackid-\(UUID().uuidString).mxf")
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent("embedded-\(UUID().uuidString).mxf")
            defer {
                try? FileManager.default.removeItem(at: source)
                try? FileManager.default.removeItem(at: destination)
            }
            try Data(rewritten(replacement)).write(to: source)
            if replacement.last == 0xFF {
                // No track ID is left to give the caption track.
                XCTAssertThrowsError(try MXFCaptionCarriage.embed(track, from: source, to: destination))
            } else {
                _ = try? MXFCaptionCarriage.embed(track, from: source, to: destination)
            }
        }
    }
}
