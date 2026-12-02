import XCTest
import AlphaSubCore
@testable import AlphaSubFormats

final class MCCFormatTests: XCTestCase {

    private func cue(_ rate: FrameRate, _ s: Int, _ e: Int, _ lines: [[TextSegment]],
                     position: SafeAreaPosition = .bottom) -> Subtitle {
        Subtitle(startTime: Timecode(totalFrames: Int64(s), frameRate: rate),
                 endTime: Timecode(totalFrames: Int64(e), frameRate: rate),
                 textBlocks: lines.map { TextBlock(segments: $0) },
                 verticalPosition: .safeArea(position))
    }

    private func track(_ rate: FrameRate, _ cues: [Subtitle]) -> Track {
        Track(name: "t", language: "", subtitles: cues, formatOrigin: nil, frameRate: rate)
    }

    // MARK: - Codec

    func testAliasCompressionRoundTrips() {
        let bytes: [UInt8] = [0x61, 0x01, 0x10, 0x96, 0x69, 0xFA, 0, 0, 0xFA, 0, 0, 0xFC, 0x80, 0x80, 0xFD, 0x80, 0x80, 0x00, 0x42]
        let text = MCCCodec.encode(bytes)
        XCTAssertEqual(text, "T10SHQRZ42")
        XCTAssertEqual(MCCCodec.decode(text), bytes)
    }

    func testRunsLongerThanNineSplit() {
        let bytes = [UInt8](repeating: 0, count: 0) + Array(repeating: [UInt8(0xFA), 0, 0], count: 11).flatMap { $0 }
        XCTAssertEqual(MCCCodec.encode(bytes), "OH")
        XCTAssertEqual(MCCCodec.decode("OH"), bytes)
    }

    func testDecodeKnownAliases() {
        XCTAssertEqual(MCCCodec.decode("GP"), [0xFA, 0, 0, 0xFB, 0x80, 0x80])
        XCTAssertEqual(MCCCodec.decode("U"), [0xE1, 0, 0, 0])
        XCTAssertNil(MCCCodec.decode("V"))
        XCTAssertNil(MCCCodec.decode("ABC"))
    }

    // MARK: - CDP

    func testCDPRoundTripAndChecksum() {
        let t = [CCTriplet(valid: true, type: 0, d1: 0x94, d2: 0x20), CCTriplet.field2Null, CCTriplet.padding]
        let tc = Timecode(h: 1, m: 2, s: 3, f: 4, frameRate: .fps25)
        let cdp = CDP.build(triplets: t, rate: .fps25, sequence: 7, timecode: tc)
        XCTAssertEqual(cdp.reduce(0) { $0 &+ Int($1) } % 256, 0)
        XCTAssertEqual(Int(cdp[2]), cdp.count)
        let parsed = CDP.parse(cdp)
        XCTAssertEqual(parsed?.rateCode, 3)
        XCTAssertEqual(parsed?.sequence, 7)
        XCTAssertEqual(parsed?.triplets, t)
        XCTAssertEqual(parsed?.timecode?.s, 3)
        XCTAssertEqual(parsed?.timecode?.f, 4)
    }

    // MARK: - Round trip

    func testExportImportRoundTrip25fps() throws {
        let r = FrameRate.fps25
        let t = track(r, [
            cue(r, 500, 600, [[TextSegment(text: "Hello, world")]]),
            cue(r, 700, 800, [[TextSegment(text: "Café ñandú")], [TextSegment(text: "second ", style: []), TextSegment(text: "italic", style: .italic)]]),
            cue(r, 1000, 1100, [[TextSegment(text: "Up top")]], position: .top),
        ])
        let data = try MCCExporter.export([t], options: ExportOptions(sourceFrameRate: r))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("File Format=MacCaption_MCC V1.0"))
        XCTAssertTrue(text.contains("Time Code Rate=25"))
        XCTAssertTrue(MCCImporter.canImport(data))

        let tracks = try MCCImporter.import(data)
        XCTAssertEqual(tracks.count, 1, "608 duplicating 708 is offered once")
        let subs = tracks[0].subtitles
        XCTAssertEqual(subs.map(\.plainText), ["Hello, world", "Café ñandú\nsecond italic", "Up top"])
        XCTAssertEqual(subs.map { $0.startTime.totalFrames }, [500, 700, 1000])
        XCTAssertEqual(subs.map { $0.endTime.totalFrames }, [600, 800, 1100])
        XCTAssertEqual(subs[2].verticalPosition, .safeArea(.top))
        XCTAssertTrue(subs[1].textBlocks[1].segments.contains { $0.style.contains(.italic) && $0.text == "italic" })
    }

    func testRoundTripDropFrameKeepsRate() throws {
        let r = FrameRate.fps29_97_df
        let t = track(r, [cue(r, 3600, 3700, [[TextSegment(text: "One")]])])
        let data = try MCCExporter.export([t], options: ExportOptions(sourceFrameRate: r))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("Time Code Rate=30DF"))
        let back = try MCCImporter.import(data)
        XCTAssertEqual(back[0].frameRate, .fps29_97_df)
        XCTAssertEqual(back[0].subtitles[0].startTime.totalFrames, 3600)
    }

    func testCueAtFrameZeroSurvives() throws {
        let r = FrameRate.fps25
        let t = track(r, [cue(r, 0, 100, [[TextSegment(text: "At zero")]])])
        let back = try MCCImporter.import(MCCExporter.export([t], options: ExportOptions(sourceFrameRate: r)))
        XCTAssertEqual(back[0].subtitles.map(\.plainText), ["At zero"])
        XCTAssertEqual(back[0].subtitles[0].startTime.totalFrames, 0, "708 loads and shows within frame 0's bandwidth")
    }

    func testDenseCuesStayInOrder() throws {
        let r = FrameRate.fps25
        let cues = (0..<20).map { cue(r, 1000 + $0 * 30, 1000 + $0 * 30 + 28, [[TextSegment(text: "Line number \($0) of the test")]]) }
        let back = try MCCImporter.import(MCCExporter.export([track(r, cues)], options: ExportOptions(sourceFrameRate: r)))
        XCTAssertEqual(back[0].subtitles.map(\.plainText), cues.map(\.plainText))
        let starts = back[0].subtitles.map { $0.startTime.totalFrames }
        XCTAssertEqual(starts, starts.sorted())
    }

    func testOnly608DecodesToCC1() throws {
        let r = FrameRate.fps25
        let t = track(r, [cue(r, 400, 500, [[TextSegment(text: "Only 608")]])])
        let frames = try CEACaptionEncoder.frames(for: t, rate: r, include608: true, include708: false)
        let timed = frames.map { (time: Timecode(totalFrames: $0.number, frameRate: r), triplets: $0.triplets) }
        let tracks = CEACaptionDecoder.tracks(from: timed, frameRate: r, origin: "test")
        XCTAssertEqual(tracks.map(\.name), ["CC1"])
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["Only 608"])
        XCTAssertEqual(tracks[0].subtitles[0].startTime.totalFrames, 400)
    }

    func testOnly708DecodesToService1() throws {
        let r = FrameRate.fps29_97_ndf
        let t = track(r, [cue(r, 900, 1000, [[TextSegment(text: "Only 708 — “quoted” ♪")]])])
        let frames = try CEACaptionEncoder.frames(for: t, rate: r, include608: false, include708: true)
        let timed = frames.map { (time: Timecode(totalFrames: $0.number, frameRate: r), triplets: $0.triplets) }
        let tracks = CEACaptionDecoder.tracks(from: timed, frameRate: r, origin: "test")
        XCTAssertEqual(tracks.map(\.name), ["CEA-708 Service 1"])
        XCTAssertEqual(tracks[0].subtitles[0].startTime.totalFrames, 900)
        XCTAssertEqual(tracks[0].subtitles[0].endTime.totalFrames, 1000)
        XCTAssertTrue(tracks[0].subtitles[0].plainText.hasPrefix("Only 708"))
        XCTAssertTrue(tracks[0].subtitles[0].plainText.contains("“quoted”"))
    }

    // MARK: - Decoding what other tools write

    private func pairs(_ s: [(UInt8, UInt8)], from start: Int, rate: FrameRate) -> [(time: Timecode, triplets: [CCTriplet])] {
        s.enumerated().map { i, p in
            (time: Timecode(totalFrames: Int64(start + i), frameRate: rate),
             triplets: [CCTriplet(valid: true, type: 0, d1: CEA608Encoder.withOddParity(p.0), d2: CEA608Encoder.withOddParity(p.1))])
        }
    }

    func testRollUpProducesGrowingCues() {
        let r = FrameRate.fps25
        // RU2, CR; "HI" ; CR ; "YO"; EDM
        let stream: [(UInt8, UInt8)] = [
            (0x14, 0x25), (0x14, 0x25), (0x14, 0x70), (0x14, 0x70),
            (0x48, 0x49), (0x14, 0x2D), (0x14, 0x2D),
            (0x59, 0x4F), (0x14, 0x2D), (0x14, 0x2D), (0x14, 0x2C), (0x14, 0x2C),
        ]
        let tracks = CEACaptionDecoder.tracks(from: pairs(stream, from: 100, rate: r), frameRate: r, origin: "test")
        XCTAssertEqual(tracks.first?.subtitles.map(\.plainText), ["HI", "HI\nYO", "YO"])   // the second CR scrolls HI off
    }

    func testRepeatedCommandsAreNotDoubleApplied() {
        let r = FrameRate.fps25
        // RCL RCL, PAC PAC, "A", EOC EOC, then two different chars
        let stream: [(UInt8, UInt8)] = [
            (0x14, 0x20), (0x14, 0x20), (0x14, 0x70), (0x14, 0x70), (0x41, 0x00), (0x14, 0x2F), (0x14, 0x2F),
            (0x14, 0x2C), (0x14, 0x2C),
        ]
        let tracks = CEACaptionDecoder.tracks(from: pairs(stream, from: 0, rate: r), frameRate: r, origin: "test")
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["A"])
    }

    func testRejectsNonMCC() {
        XCTAssertThrowsError(try MCCImporter.import(Data("1\n00:00:01,000 --> 00:00:02,000\nhi\n".utf8)))
        XCTAssertFalse(MCCImporter.canImport(Data("Scenarist_SCC V1.0".utf8)))
    }

    func testUnsupportedRateThrows() {
        let r = FrameRate.fps48
        let t = track(r, [cue(r, 10, 20, [[TextSegment(text: "x")]])])
        XCTAssertThrowsError(try MCCExporter.export([t], options: ExportOptions(sourceFrameRate: r)))
    }

    /// The layout another subtitling tool writes: uncompressed hex, no time code section,
    /// a service-information section naming the language, and one byte after the packet.
    func testImportsPlainHexWithServiceInfoAndTrailingByte() throws {
        let rate = FrameRate.fps24
        let track = Track(name: "t", language: "", subtitles: [
            Subtitle(startTime: Timecode(h: 1, m: 1, s: 44, f: 5, frameRate: rate), endTime: Timecode(h: 1, m: 1, s: 46, f: 0, frameRate: rate),
                     textBlocks: [TextBlock(segments: [TextSegment(text: "Can you see?")])]),
        ], formatOrigin: nil, frameRate: rate)

        var out = "File Format=MacCaption_MCC V1.0\n\nCreation Program=Other Tool \nTime Code Rate=24\n\n"
        for f in try CEACaptionEncoder.frames(for: track, rate: rate) {
            var cdp: [UInt8] = [0x96, 0x69, 0, 0x2F, 0x7F, UInt8((f.number >> 8) & 0xFF), UInt8(f.number & 0xFF), 0x72, 0xE0 | UInt8(f.triplets.count)]
            for t in f.triplets { cdp += [t.headerByte, t.d1, t.d2] }
            cdp += [0x73, 0xF1, 0xE0, 0x65, 0x6E, 0x67, 0xC1, 0xFF, 0xFF, 0x74, UInt8((f.number >> 8) & 0xFF), UInt8(f.number & 0xFF), 0]
            cdp[2] = UInt8(cdp.count)
            cdp[cdp.count - 1] = UInt8((256 - cdp.dropLast().reduce(0) { $0 + Int($1) } % 256) % 256)
            let bytes: [UInt8] = [0x61, 0x01, UInt8(cdp.count)] + cdp + [0xBB]
            let tc = Timecode(totalFrames: f.number, frameRate: rate).smpteString
            out += "\(tc)\t" + bytes.map { String(format: "%02X", $0) }.joined() + "\n"
        }

        let tracks = try MCCImporter.import(Data(out.utf8))
        XCTAssertEqual(tracks.first?.frameRate, .fps24)
        XCTAssertEqual(tracks.map(\.name), ["CEA-708 Service 1"])
        XCTAssertEqual(tracks[0].subtitles.map(\.plainText), ["Can you see?"])
        XCTAssertEqual(tracks[0].subtitles[0].startTime.smpteString, "01:01:44:05")
        XCTAssertEqual(tracks[0].subtitles[0].endTime.smpteString, "01:01:46:00")
    }
}
