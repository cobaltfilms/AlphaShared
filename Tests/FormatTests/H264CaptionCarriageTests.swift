import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class H264CaptionCarriageTests: XCTestCase {

    // MARK: - A tiny MP4 with a fake H.264 track and a fake audio track

    private func box(_ t: String, _ p: [UInt8]) -> [UInt8] { MP4Bytes.be32(UInt32(8 + p.count)) + MP4Bytes.fourCC(t) + p }
    private func full(_ t: String, version: UInt8 = 0, _ p: [UInt8]) -> [UInt8] { box(t, [version, 0, 0, 0] + p) }
    private let u32 = MP4Bytes.be32

    /// `ptsOrder[i]` is the presentation frame of the i-th sample in decode order.
    private func makeMP4(frames: Int = 60, fps: UInt32 = 25, ptsOrder: [Int]? = nil) -> (data: Data, audio: [[UInt8]]) {
        let order = ptsOrder ?? Array(0..<frames)
        var videoSamples: [[UInt8]] = []
        var audioSamples: [[UInt8]] = []
        for i in 0..<frames {
            let aud: [UInt8] = u32(2) + [0x09, 0xF0]
            let slice: [UInt8] = u32(4) + [i == 0 ? 0x65 : 0x41, 0x88, UInt8(i & 0x7F), 0x00]
            videoSamples.append(aud + slice)
            audioSamples.append([UInt8](repeating: UInt8(0xA0 + i % 16), count: 6))
        }
        let ftyp = box("ftyp", Array("isom".utf8) + u32(0) + Array("isomavc1".utf8))

        func moov(offsets: [UInt32]) -> [UInt8] {
            let avcC = box("avcC", [1, 0x64, 0, 0x1F, 0xFF, 0xE0, 0])         // length size 4, no SPS/PPS
            let avc1 = box("avc1", [UInt8](repeating: 0, count: 6) + [0, 1] + [UInt8](repeating: 0, count: 70) + avcC)
            let vStsd = full("stsd", u32(1) + avc1)
            let mp4a = box("mp4a", [UInt8](repeating: 0, count: 28))
            let aStsd = full("stsd", u32(1) + mp4a)
            let vStts = full("stts", u32(1) + u32(UInt32(frames)) + u32(1000))
            let aStts = full("stts", u32(1) + u32(UInt32(frames)) + u32(1024))
            // Composition offsets in timescale units (version 1 = signed).
            var cttsBody = u32(UInt32(frames))
            for i in 0..<frames { cttsBody += u32(1) + u32(UInt32(bitPattern: Int32((order[i] - i) * 1000))) }
            let ctts = full("ctts", version: 1, cttsBody)
            func sizes(_ s: [[UInt8]]) -> [UInt8] { full("stsz", u32(0) + u32(UInt32(s.count)) + s.flatMap { u32(UInt32($0.count)) }) }
            let stsc = full("stsc", u32(1) + u32(1) + u32(1) + u32(1))          // one sample per chunk
            func stco(_ o: [UInt32]) -> [UInt8] { full("stco", u32(UInt32(o.count)) + o.flatMap { u32($0) }) }
            func trak(_ handler: String, _ stbl: [UInt8], scale: UInt32) -> [UInt8] {
                let mdhd = full("mdhd", u32(0) + u32(0) + u32(scale) + u32(0) + [0x55, 0xC4, 0, 0])
                let hdlr = full("hdlr", u32(0) + Array(handler.utf8) + [UInt8](repeating: 0, count: 13))
                return box("trak", box("mdia", mdhd + hdlr + box("minf", box("stbl", stbl))))
            }
            let vOff = stride(from: 0, to: offsets.count, by: 2).map { offsets[$0] }
            let aOff = stride(from: 1, to: offsets.count, by: 2).map { offsets[$0] }
            let v = trak("vide", vStsd + vStts + ctts + sizes(videoSamples) + stsc + stco(vOff), scale: 1000 * fps)
            let a = trak("soun", aStsd + aStts + sizes(audioSamples) + stsc + stco(aOff), scale: 48000)
            return box("moov", v + a)
        }

        // Interleaved: V0 A0 V1 A1 ... — chunk offsets depend on the moov size, which they do not change.
        let moovSize = moov(offsets: [UInt32](repeating: 0, count: frames * 2)).count
        var cursor = UInt32(ftyp.count + moovSize + 8)
        var offsets: [UInt32] = []
        var mdat: [UInt8] = []
        for i in 0..<frames {
            offsets.append(cursor); mdat += videoSamples[i]; cursor += UInt32(videoSamples[i].count)
            offsets.append(cursor); mdat += audioSamples[i]; cursor += UInt32(audioSamples[i].count)
        }
        return (Data(ftyp + moov(offsets: offsets) + box("mdat", mdat)), audioSamples)
    }

    private func tempURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    }

    private func captionTrack(_ rate: FrameRate) -> Track {
        func cue(_ s: Int64, _ e: Int64, _ t: String) -> Subtitle {
            Subtitle(startTime: Timecode(totalFrames: s, frameRate: rate), endTime: Timecode(totalFrames: e, frameRate: rate),
                     textBlocks: [TextBlock(segments: [TextSegment(text: t)])])
        }
        return Track(name: "t", language: "", subtitles: [cue(20, 30, "First"), cue(36, 48, "Second")],
                     formatOrigin: nil, frameRate: rate)
    }

    // MARK: - Tests

    func testEmbedThenExtractRoundTrip() throws {
        let src = tempURL("in.mp4"), dst = tempURL("out.mp4")
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        try makeMP4().data.write(to: src)

        try H264CaptionCarriage.embed(captionTrack(.fps25), from: src, to: dst)
        let tracks = try H264CaptionCarriage.extract(from: dst)
        XCTAssertEqual(tracks.count, 1)
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["First", "Second"])
        XCTAssertEqual(tracks[0].subtitles.map { $0.startTime.totalFrames }, [20, 36])
        XCTAssertEqual(tracks[0].subtitles.map { $0.endTime.totalFrames }, [30, 48])
    }

    func testOtherTracksAreCopiedUnchanged() throws {
        let src = tempURL("in.mp4"), dst = tempURL("out.mp4")
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        let made = makeMP4()
        try made.data.write(to: src)
        try H264CaptionCarriage.embed(captionTrack(.fps25), from: src, to: dst)

        let file = try MP4File(url: dst)
        let tables = try file.traks.map { try MP4SampleTable(trak: $0) }
        let audio = try XCTUnwrap(tables.first { $0.handler == "soun" })
        var got: [[UInt8]] = []
        for chunk in audio.chunks { got.append(try file.bytes(chunk.offset, Int(audio.sampleSizes[chunk.firstSample]))) }
        XCTAssertEqual(got, made.audio)
        let video = try XCTUnwrap(tables.first { $0.handler == "vide" })
        XCTAssertEqual(video.sampleSizes.count, 60)
        XCTAssertGreaterThan(video.sampleSizes.reduce(0, +), try MP4SampleTable(trak: MP4File(url: src).traks[0]).sampleSizes.reduce(0, +))
    }

    func testReorderedFramesLandOnPresentationFrames() throws {
        // Decode order I P B B: presentation frames 0 3 1 2, repeated.
        let order = (0..<15).flatMap { g in [0, 3, 1, 2].map { g * 4 + $0 } }
        let src = tempURL("in.mp4"), dst = tempURL("out.mp4")
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        try makeMP4(ptsOrder: order).data.write(to: src)

        try H264CaptionCarriage.embed(captionTrack(.fps25), from: src, to: dst)
        let tracks = try H264CaptionCarriage.extract(from: dst)
        XCTAssertEqual(tracks[0].subtitles.map { $0.startTime.totalFrames }, [20, 36])
    }

    func testEmbeddingAgainReplacesRatherThanStacks() throws {
        let a = tempURL("a.mp4"), b = tempURL("b.mp4"), c = tempURL("c.mp4")
        defer { [a, b, c].forEach { try? FileManager.default.removeItem(at: $0) } }
        try makeMP4().data.write(to: a)
        try H264CaptionCarriage.embed(captionTrack(.fps25), from: a, to: b)
        try H264CaptionCarriage.embed(captionTrack(.fps25), from: b, to: c)
        XCTAssertEqual(try Data(contentsOf: b).count, try Data(contentsOf: c).count)
        XCTAssertEqual(try H264CaptionCarriage.extract(from: c)[0].subtitles.count, 2)
    }

    func testStartTimecodeShiftsCues() throws {
        let rate = FrameRate.fps25
        let start = Timecode(h: 1, m: 0, s: 0, f: 0, frameRate: rate)
        let src = tempURL("in.mp4"), dst = tempURL("out.mp4")
        defer { try? FileManager.default.removeItem(at: src); try? FileManager.default.removeItem(at: dst) }
        try makeMP4().data.write(to: src)

        func cue(_ s: Int64, _ t: String) -> Subtitle {
            Subtitle(startTime: Timecode(totalFrames: start.totalFrames + s, frameRate: rate),
                     endTime: Timecode(totalFrames: start.totalFrames + s + 10, frameRate: rate),
                     textBlocks: [TextBlock(segments: [TextSegment(text: t)])])
        }
        let track = Track(name: "t", language: "", subtitles: [cue(20, "Hour one")], formatOrigin: nil, frameRate: rate)
        try H264CaptionCarriage.embed(track, from: src, to: dst, startTimecode: start)
        let back = try H264CaptionCarriage.extract(from: dst, startTimecode: start)
        XCTAssertEqual(back[0].subtitles[0].startTime.totalFrames, start.totalFrames + 20)
    }

    func testRefusesSameFileAndNonMP4() throws {
        let src = tempURL("in.mp4")
        defer { try? FileManager.default.removeItem(at: src) }
        try makeMP4().data.write(to: src)
        XCTAssertThrowsError(try H264CaptionCarriage.embed(captionTrack(.fps25), from: src, to: src))
        let junk = tempURL("junk.mp4")
        defer { try? FileManager.default.removeItem(at: junk) }
        try Data("not an mp4 at all".utf8).write(to: junk)
        XCTAssertThrowsError(try H264CaptionCarriage.extract(from: junk))
    }

    func testSEIEmulationPreventionRoundTrips() throws {
        // A cc_data block containing 00 00 01 must survive escaping.
        let t = [CCTriplet(valid: false, type: 2, d1: 0, d2: 0), CCTriplet(valid: false, type: 2, d1: 0, d2: 1)]
        let nal = H264CaptionCarriage.seiNAL(t)
        var sample = MP4Bytes.be32(UInt32(nal.count)) + nal
        sample += MP4Bytes.be32(2) + [0x41, 0x00]
        XCTAssertEqual(try H264CaptionCarriage.captionTriplets(in: sample, lengthSize: 4), t)
    }

    /// Writes a file for inspection with ffprobe. Set A72_SRC / A72_DST to run.
    func testEmbedIntoRealFileWhenRequested() throws {
        let env = ProcessInfo.processInfo.environment
        guard let src = env["A72_SRC"], let dst = env["A72_DST"] else { throw XCTSkip("A72_SRC / A72_DST not set") }
        let rate = FrameRate.fps25
        try H264CaptionCarriage.embed(captionTrack(rate), from: URL(fileURLWithPath: src), to: URL(fileURLWithPath: dst))
    }
}
