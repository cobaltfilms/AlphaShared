import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class MXFCaptionCarriageTests: XCTestCase {

    private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/prores_pcm_25fps.mxf")

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    }

    private func captionTrack(_ rate: FrameRate = .fps25, _ a: String = "First", _ b: String = "Second") -> Track {
        func cue(_ s: Int64, _ e: Int64, _ t: String) -> Subtitle {
            Subtitle(startTime: Timecode(totalFrames: s, frameRate: rate), endTime: Timecode(totalFrames: e, frameRate: rate),
                     textBlocks: [TextBlock(segments: [TextSegment(text: t)])])
        }
        return Track(name: "t", language: "", subtitles: [cue(12, 18, a), cue(22, 29, b)], formatOrigin: nil, frameRate: rate)
    }

    // MARK: - An independent KLV walker (deliberately not the production one)

    private struct Item { var offset: Int; var key: [UInt8]; var value: Range<Int>; var end: Int }

    private func walk(_ d: Data) -> [Item] {
        var out: [Item] = []
        var i = 0
        while i + 17 <= d.count {
            let key = [UInt8](d[i..<(i + 16)])
            var p = i + 16
            var len = Int(d[p]); p += 1
            if len >= 0x80 {
                let n = len & 0x7F
                len = 0
                for _ in 0..<n { len = len << 8 | Int(d[p]); p += 1 }
            }
            out.append(Item(offset: i, key: key, value: p..<(p + len), end: p + len))
            i = p + len
        }
        return out
    }

    private func isPartition(_ k: [UInt8]) -> Bool {
        Array(k[0..<13]) == [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01] && (2...4).contains(k[13])
    }
    private func isSystemItem(_ k: [UInt8]) -> Bool {
        Array(k[8..<13]) == [0x0D, 0x01, 0x03, 0x01, 0x04] && k[4] == 0x02 && k[5] == 0x05
    }
    private func isIndex(_ k: [UInt8]) -> Bool { k[5] == 0x53 && k[10] == 0x02 && k[13] == 0x10 }
    private func isGC(_ k: [UInt8], item: UInt8) -> Bool { k[8] == 0x0D && k[9] == 0x01 && k[10] == 0x03 && k[12] == item }

    // MARK: - Tests

    func testEmbedThenExtractRoundTrip() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)
        let tracks = try MXFCaptionCarriage.extract(from: dst)
        XCTAssertEqual(tracks.map(\.name), ["CEA-708 Service 1"])
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["First", "Second"])
        XCTAssertEqual(tracks[0].subtitles.map { $0.startTime.totalFrames }, [12, 22])
        XCTAssertEqual(tracks[0].subtitles.map { $0.endTime.totalFrames }, [18, 29])
    }

    func testPictureAndSoundBytesAreUntouched() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)
        let a = try Data(contentsOf: fixture), b = try Data(contentsOf: dst)

        func essence(_ d: Data) -> [Data] {
            walk(d).filter { isGC($0.key, item: 0x15) || isGC($0.key, item: 0x16) }.map { d[$0.value] }
        }
        XCTAssertEqual(essence(a).count, 60, "30 frames of picture and 30 of sound")
        XCTAssertEqual(essence(a), essence(b))
    }

    func testEveryContentPackageGainsOneANCElement() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)
        let d = try Data(contentsOf: dst)
        let items = walk(d)
        let anc = items.filter { isGC($0.key, item: 0x17) }
        XCTAssertEqual(items.filter { isSystemItem($0.key) }.count, 30)
        XCTAssertEqual(anc.count, 30)

        // Each element is a 436M payload holding one DID 61h / SDID 01h packet carrying a CDP.
        for e in anc {
            let v = [UInt8](d[e.value])
            XCTAssertEqual(MP4Bytes.u16(v, 0), 1, "one ANC packet")
            XCTAssertEqual(v[4], 1, "VANC frame wrapping")
            XCTAssertEqual(v[5], 4, "8-bit luma sample coding")
            let length = Int(MP4Bytes.u32(v, 8)), dc = Int(v[18])
            XCTAssertEqual(length % 4, 0)
            XCTAssertEqual(Array(v[16..<18]), [0x61, 0x01])
            let cdp = Array(v[19..<(19 + dc)])
            XCTAssertEqual(Array(cdp.prefix(2)), [0x96, 0x69])
            XCTAssertEqual(cdp.reduce(0) { $0 + Int($1) } % 256, 0, "CDP checksum")
        }
    }

    func testIndexStillPointsAtTheContentPackages() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)

        // FFmpeg's index counts from the first system item; the rewrite must keep that relationship.
        func relationship(_ url: URL) throws -> (offsets: [UInt64], positions: [UInt64]) {
            let d = try Data(contentsOf: url)
            let items = walk(d)
            let systems = items.filter { isSystemItem($0.key) }.map { UInt64($0.offset) }
            var offsets: [UInt64] = []
            for item in items where isIndex(item.key) {
                var i = item.value.lowerBound
                while i + 4 <= item.value.upperBound {
                    let tag = UInt16(d[i]) << 8 | UInt16(d[i + 1]), n = Int(d[i + 2]) << 8 | Int(d[i + 3])
                    if tag == 0x3F0A {
                        let v = [UInt8](d[(i + 4)..<(i + 4 + n)])
                        let count = Int(MP4Bytes.u32(v, 0)), stride = Int(MP4Bytes.u32(v, 4))
                        offsets += (0..<count).map { MP4Bytes.u64(v, 8 + $0 * stride + 3) }
                    }
                    i += 4 + n
                }
            }
            return (offsets, systems.map { $0 - systems[0] })
        }
        let before = try relationship(fixture), after = try relationship(dst)
        XCTAssertEqual(before.offsets.count, 30)
        XCTAssertEqual(before.offsets, before.positions)
        XCTAssertEqual(after.offsets, after.positions)
    }

    func testPartitionsAndRIPStayConsistent() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)
        let d = try Data(contentsOf: dst)
        let items = walk(d)
        let parts = items.filter { isPartition($0.key) }
        XCTAssertEqual(parts.count, 3)

        for (n, p) in parts.enumerated() {
            let v = [UInt8](d[p.value])
            XCTAssertEqual(MP4Bytes.u64(v, 8), UInt64(p.offset), "ThisPartition")
            XCTAssertEqual(MP4Bytes.u64(v, 16), n == 0 ? 0 : UInt64(parts[n - 1].offset), "PreviousPartition")
            XCTAssertEqual(MP4Bytes.u64(v, 24), UInt64(parts.last!.offset), "FooterPartition")
            let count = Int(MP4Bytes.u32(v, 80))
            let labels = (0..<count).map { Array(v[(88 + 16 * $0)..<(104 + 16 * $0)]) }
            XCTAssertTrue(labels.contains([0x06, 0x0E, 0x2B, 0x34, 0x04, 0x01, 0x01, 0x0A, 0x0D, 0x01, 0x03, 0x01, 0x02, 0x0E, 0x00, 0x00]))
        }
        // HeaderByteCount runs from the primer to the next partition.
        let hv = [UInt8](d[parts[0].value])
        let primer = try XCTUnwrap(items.first { $0.key[4] == 0x02 && $0.key[5] == 0x05 && $0.key[10] == 0x02 && $0.key[13] == 0x05 })
        XCTAssertEqual(UInt64(primer.offset) + MP4Bytes.u64(hv, 32), UInt64(parts[1].offset))

        let rip = try XCTUnwrap(items.last)
        XCTAssertEqual(rip.key[13], 0x11)
        XCTAssertEqual(rip.end, d.count)
        let rv = [UInt8](d[rip.value])
        let entries = (rv.count - 4) / 12
        XCTAssertEqual(entries, 3)
        XCTAssertEqual((0..<entries).map { MP4Bytes.u64(rv, $0 * 12 + 4) }, parts.map { UInt64($0.offset) })
    }

    func testKAGAlignmentIsKept() throws {
        let dst = tempURL("out.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: dst)
        let d = try Data(contentsOf: dst)
        var start = 0
        var checked = 0
        for item in walk(d) {
            if isPartition(item.key) { start = item.offset }
            if isGC(item.key, item: 0x15) || isGC(item.key, item: 0x16) || isGC(item.key, item: 0x17) {
                XCTAssertEqual((item.offset - start) % 512, 0, "element at \(item.offset) is not KAG aligned")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 90)
    }

    func testEmbeddingAgainReplacesTheTrack() throws {
        let one = tempURL("one.mxf"), two = tempURL("two.mxf")
        defer { try? FileManager.default.removeItem(at: one); try? FileManager.default.removeItem(at: two) }
        try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: one)
        try MXFCaptionCarriage.embed(captionTrack(.fps25, "Third", "Fourth"), from: one, to: two)

        let tracks = try MXFCaptionCarriage.extract(from: two)
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["Third", "Fourth"])
        XCTAssertEqual(try Data(contentsOf: one).count, try Data(contentsOf: two).count)
        let anc = walk(try Data(contentsOf: two)).filter { isGC($0.key, item: 0x17) }
        XCTAssertEqual(anc.count, 30, "one element per content package, not two")
    }

    func testExtractFromAFileWithoutCaptionsIsEmpty() throws {
        XCTAssertEqual(try MXFCaptionCarriage.extract(from: fixture).count, 0)
    }

    func testRefusesSameFileAndNonMXF() throws {
        XCTAssertThrowsError(try MXFCaptionCarriage.embed(captionTrack(), from: fixture, to: fixture))
        let junk = tempURL("junk.mxf")
        defer { try? FileManager.default.removeItem(at: junk) }
        try Data("definitely not an MXF file, just text".utf8).write(to: junk)
        XCTAssertThrowsError(try MXFCaptionCarriage.extract(from: junk))
        XCTAssertThrowsError(try MXFCaptionCarriage.embed(captionTrack(), from: junk, to: tempURL("x.mxf")))
    }

    // MARK: - The facade

    func testInfoReportsFrameCountAndRate() throws {
        let info = try VideoCaptionCarriage.info(of: fixture)
        XCTAssertEqual(info.frames, 30)
        XCTAssertEqual(info.rate, .fps25)
    }

    func testStartIsInferredWhenCuesSitBeyondThePicture() {
        let rate = FrameRate.fps25
        func track(at frame: Int64) -> Track {
            let s = Subtitle(startTime: Timecode(totalFrames: frame, frameRate: rate), endTime: Timecode(totalFrames: frame + 10, frameRate: rate),
                             textBlocks: [TextBlock(segments: [TextSegment(text: "x")])])
            return Track(name: "t", language: "", subtitles: [s], formatOrigin: nil, frameRate: rate)
        }
        let info = (frames: 30, rate: rate)
        XCTAssertEqual(VideoCaptionCarriage.inferredStart(for: track(at: 12), in: info).totalFrames, 0)
        let hour = Int64(3600 * 25)
        XCTAssertEqual(VideoCaptionCarriage.inferredStart(for: track(at: hour + 12), in: info).totalFrames, hour)
        XCTAssertEqual(VideoCaptionCarriage.inferredStart(for: track(at: 10 * hour + 5), in: info).totalFrames, 10 * hour)
    }

    func testFacadeRoutesByExtension() throws {
        XCTAssertTrue(VideoCaptionCarriage.supports(URL(fileURLWithPath: "/a/b.MXF")))
        XCTAssertTrue(VideoCaptionCarriage.supports(URL(fileURLWithPath: "/a/b.mov")))
        XCTAssertFalse(VideoCaptionCarriage.supports(URL(fileURLWithPath: "/a/b.mkv")))
        let dst = tempURL("viafacade.mxf")
        defer { try? FileManager.default.removeItem(at: dst) }
        try VideoCaptionCarriage.embed(captionTrack(), from: fixture, to: dst, startTimecode: nil)
        XCTAssertEqual(try VideoCaptionCarriage.extract(from: dst, startTimecode: nil)[0].subtitles.count, 2)
    }
}
