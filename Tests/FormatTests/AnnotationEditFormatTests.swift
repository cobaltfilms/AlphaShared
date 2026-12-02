import XCTest
import AppKit
import AlphaSubCore
@testable import AlphaSubFormats

final class AnnotationEditFormatTests: XCTestCase {

    /// A real project from the private samples (`mvtt/`); skips without it.
    private func sample(_ name: String) throws -> Data {
        try Data(contentsOf: PrivateFixtures.requireSample("mvtt/\(name)"))
    }

    // MARK: - Real projects (private samples)

    /// Recent Annotation Edit: NSDecimalNumber times, 25 fps, an empty
    /// "New Track" next to the real one.
    func testRecentProject() throws {
        let data = try sample("sample_A.mvtt")
        XCTAssertTrue(AnnotationEditImporter.canImport(data))

        let tracks = try AnnotationEditImporter.import(data, options: nil)
        XCTAssertEqual(tracks.count, 1, "the empty 'New Track' is dropped")
        let track = try XCTUnwrap(tracks.first)
        XCTAssertNotEqual(track.name, "New Track", "the real track is the one kept")
        XCTAssertFalse(track.name.isEmpty)
        XCTAssertEqual(track.frameRate, .fps25)
        XCTAssertEqual(track.formatOrigin, "mvtt")
        XCTAssertEqual(track.subtitles.count, 32)

        let first = try XCTUnwrap(track.subtitles.first)
        XCTAssertEqual(first.startTime.smpteString, "00:00:13:20")
        XCTAssertEqual(first.endTime.smpteString, "00:00:16:05")
        XCTAssertEqual(first.textBlocks.count, 1)
        XCTAssertEqual(first.plainText.count, 33, "the whole first line, decoded")
        let last = try XCTUnwrap(track.subtitles.last)
        XCTAssertEqual(last.startTime.smpteString, "00:17:41:09")
        XCTAssertEqual(last.endTime.smpteString, "00:17:43:12")
    }

    /// Times archived as doubles, two-line cues, and top-placed cues.
    func testProjectWithDoubleTimesAndTopCues() throws {
        let tracks = try AnnotationEditImporter.import(try sample("sample_B.mvtt"), options: nil)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.subtitles.count, 29)

        let first = try XCTUnwrap(track.subtitles.first)
        XCTAssertEqual(first.startTime.smpteString, "00:09:27:24")
        XCTAssertEqual(first.endTime.smpteString, "00:09:32:08")
        XCTAssertEqual(first.textBlocks.map(\.plainText.count), [52, 29],
                       "a two-line cue, both lines whole")
        XCTAssertEqual(first.verticalPosition, .safeArea(.top))
        XCTAssertTrue(first.useCustomPosition)

        XCTAssertEqual(track.subtitles.filter(\.useCustomPosition).count, 4)
    }

    func testRegistryDetectsProjectFromBytes() throws {
        registerAllFormats()
        let importer = FormatRegistry.shared.detectFormat(from: try sample("sample_A.mvtt"))
        XCTAssertEqual(importer?.formatID, .annotationEdit)
        XCTAssertNotNil(FormatRegistry.shared.importer(forFileExtension: "mvtt"))
    }

    func testOtherBinaryPlistIsNotClaimed() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["a": 1], format: .binary, options: 0)
        XCTAssertFalse(AnnotationEditImporter.canImport(plist))
        XCTAssertThrowsError(try AnnotationEditImporter.import(Data("bplist00garbage".utf8), options: nil))
    }

    // MARK: - Synthetic archive: what the samples don't exercise

    func testDropFrameItalicsUnknownClassesAndOrdering() throws {
        let italicFont = NSFontManager.shared.convert(
            NSFont(name: "Helvetica", size: 12)!, toHaveTrait: .italicFontMask)
        let partial = NSMutableAttributedString(string: "Plain ")
        partial.append(NSAttributedString(string: "slanted\nnext", attributes: [.font: italicFont]))
        partial.append(NSAttributedString(string: " line  ", attributes: [.obliqueness: 0.2]))

        let late = FakeTextBox(start: NSDecimalNumber(value: 1_800_000 + 600), end: NSNumber(value: 1_800_000 + 1200),
                               text: "Later", italic: true, karaoke: [FakeKaraoke()])
        let early = FakeTextBox(start: NSDecimalNumber(value: 1_800_000), end: NSNumber(value: 1_800_000 + 300),
                                text: partial, italic: false, karaoke: [])
        let track = FakeTrack(title: "FR", language: "French", entries: [late, early])

        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.setClassName("TrackEntry", for: FakeTrack.self)
        archiver.setClassName("TextBoxEntry", for: FakeTextBox.self)
        archiver.setClassName("KaraokeEntry", for: FakeKaraoke.self)
        archiver.encode(NSMutableArray(array: [track]), forKey: "tracks")
        archiver.encode(["timeBase": 30, "isNTSC": true, "isNDF": false,
                         "frameRate": 29.97, "timecodeString": "29.97 fps DF"] as NSDictionary,
                        forKey: "timecodeInfo")
        archiver.finishEncoding()

        let data = archiver.encodedData
        XCTAssertTrue(AnnotationEditImporter.canImport(data))
        let tracks = try AnnotationEditImporter.import(data, options: nil)
        let imported = try XCTUnwrap(tracks.first)
        XCTAssertEqual(imported.frameRate, .fps29_97_df)
        XCTAssertEqual(imported.language, "fr")
        XCTAssertEqual(imported.subtitles.map(\.plainText), ["Plain slanted\nnext line", "Later"],
                       "cues are sorted by start; trailing spaces are dropped")

        let cue = imported.subtitles[0]
        XCTAssertEqual(cue.textBlocks.count, 2)
        XCTAssertEqual(cue.textBlocks[0].segments.map(\.text), ["Plain ", "slanted"])
        XCTAssertEqual(cue.textBlocks[0].segments.map { $0.style.contains(.italic) }, [false, true])
        XCTAssertEqual(cue.textBlocks[1].segments.map(\.text), ["next", " line"])
        XCTAssertTrue(cue.textBlocks[1].segments.allSatisfy { $0.style.contains(.italic) },
                      "font italic and faux-italic obliqueness both count")

        // 3000 s at 29.97 DF; 600 units = 1 s later.
        XCTAssertEqual(cue.startTime, Timecode.fromSeconds(3000, frameRate: .fps29_97_df, rounding: .nearest))
        let later = imported.subtitles[1]
        XCTAssertTrue(later.textBlocks.allSatisfy { $0.segments.allSatisfy { $0.style.contains(.italic) } },
                      "styleItalic makes the whole cue italic")
    }

    func testNoTimecodeInfoLeavesRateForTheAppToAsk() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: false)
        archiver.setClassName("TrackEntry", for: FakeTrack.self)
        archiver.setClassName("TextBoxEntry", for: FakeTextBox.self)
        let box = FakeTextBox(start: 6000, end: 7800, text: "U/T", italic: false, karaoke: [])
        archiver.encode([FakeTrack(title: "Arte", language: nil, entries: [box])] as NSArray, forKey: "tracks")
        archiver.finishEncoding()

        let track = try XCTUnwrap(try AnnotationEditImporter.import(archiver.encodedData, options: nil).first)
        XCTAssertNil(track.frameRate)
        XCTAssertEqual(track.subtitles.first?.startTime.seconds, 10)
        XCTAssertEqual(track.subtitles.first?.endTime.seconds, 13)
    }

    func testFrameRateLabels() {
        func rate(_ label: String, _ fps: Double, ndf: Bool = true) -> FrameRate? {
            AnnotationEditImporter.frameRate(fromTimecodeInfo: [
                "timecodeString": label, "frameRate": fps, "isNDF": ndf] as NSDictionary)
        }
        XCTAssertEqual(rate("23.976 fps", 23.976), .fps23_976)
        XCTAssertEqual(rate("24 fps ", 24), .fps24)
        XCTAssertEqual(rate("25 fps ", 25, ndf: false), .fps25)
        XCTAssertEqual(rate(" 29.97 fps NDF ", 29.97), .fps29_97_ndf)
        XCTAssertEqual(rate("29.97 fps DF", 29.97), .fps29_97_df)
        XCTAssertEqual(rate("59.94 fps DF", 59.94), .fps59_94_df)
        XCTAssertEqual(rate("50 fps", 50), .fps50)
    }
}

// MARK: - Archive fakes (encode under Annotation Edit's class names)

@objc(AETestFakeTrack) private final class FakeTrack: NSObject, NSCoding {
    let title: String, language: String?, entries: [FakeTextBox]
    init(title: String, language: String?, entries: [FakeTextBox]) {
        self.title = title; self.language = language; self.entries = entries
    }
    func encode(with coder: NSCoder) {
        coder.encode(title, forKey: "title")
        coder.encode(language, forKey: "translatedLanguage")
        coder.encode(NSMutableArray(array: entries), forKey: "textBoxEntries")
        coder.encode(0, forKey: "trackOffset")
    }
    required init?(coder: NSCoder) { nil }
}

@objc(AETestFakeTextBox) private final class FakeTextBox: NSObject, NSCoding {
    let start: NSNumber, end: NSNumber, text: Any, italic: Bool, karaoke: [FakeKaraoke]
    init(start: NSNumber, end: NSNumber, text: Any, italic: Bool, karaoke: [FakeKaraoke]) {
        self.start = start; self.end = end; self.text = text; self.italic = italic; self.karaoke = karaoke
    }
    func encode(with coder: NSCoder) {
        coder.encode(start, forKey: "start")
        coder.encode(end, forKey: "end")
        coder.encode(text, forKey: "textEntry")
        coder.encode(italic ? NSNumber(value: true) : nil, forKey: "styleItalic")
        coder.encode(karaoke as NSArray, forKey: "karaokeEntries")
    }
    required init?(coder: NSCoder) { nil }
}

@objc(AETestFakeKaraoke) private final class FakeKaraoke: NSObject, NSCoding {
    override init() {}
    func encode(with coder: NSCoder) { coder.encode("x", forKey: "word") }
    required init?(coder: NSCoder) { nil }
}
