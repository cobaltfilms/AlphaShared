import XCTest
import AlphaSubCore
import AlphaSubFormats
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite
import AlphaSubDCPNaming

/// A DCP timed-text document describes ONE reel and is timed on that reel:
/// `StartTime` is the reel's own zero and TimeIn/TimeOut count from there, so
/// reel 2's first cue restarts at 00:00:00:00 exactly like reel 1's. This
/// holds for SMPTE 428-7 and InterOp CineCanvas alike — there is no
/// composition offset anywhere in the file.
///
/// This was briefly written the other way, and the arithmetic mattered on a
/// real deliverable: measured cue-by-cue against a festival-played reference
/// package of the same film (reel 1 = 599 edit units), 1033 of 1034
/// reel-2 cues we wrote sat exactly 599 frames — one reel-1 duration — late,
/// and the tail ran past the reel end (ClairMeta: "subtitle exceeds reel
/// duration"). The reader carried the mirror-image subtraction, so our own
/// round trip looked clean and only someone else's player showed it.
final class SMPTEReelRelativeTimeTests: XCTestCase {

    private var outputDir: URL!

    override func setUpWithError() throws {
        registerAllFormats()
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-smpte-reeltime-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let outputDir { try? FileManager.default.removeItem(at: outputDir) }
    }

    private func cue(_ text: String, start: Double, end: Double) -> Subtitle {
        Subtitle(startTime: Timecode.fromSeconds(start, frameRate: .fps24),
                 endTime: Timecode.fromSeconds(end, frameRate: .fps24),
                 textBlocks: [TextBlock(plainText: text)])
    }

    /// Two reels of 10 s (240 edit units @ 24 fps): reel 2 starts at
    /// composition time 10 s.
    private func twoReelComposition(standard: DCPStandard) -> DCPComposition {
        var ov = DCPComposition(standard: standard, title: "OV",
                                editRateNum: 24, editRateDen: 1)
        for _ in 0..<2 {
            let pic = DCPAssetRef(kind: .picture, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
            let snd = DCPAssetRef(kind: .sound, editRateNum: 24,
                                  intrinsicDuration: 240, duration: 240)
            ov.reels.append(DCPReel(picture: pic, sound: snd))
        }
        return ov
    }

    private func twoReelTrack() -> Track {
        var track = Track(name: "FR", language: "fr")
        track.frameRate = .fps24
        track.subtitles = [
            cue("Reel one", start: 2, end: 4),
            cue("Reel two", start: 12, end: 14),   // 2 s into reel 2
        ]
        return track
    }

    private func writePackage(standard: DCPStandard, name: String) throws -> URL {
        let ov = twoReelComposition(standard: standard)
        let reels = ReelMapper.splitIntoReels(track: twoReelTrack(),
                                              reelDurations: [240, 240], editRate: 24)
        // The writer's input contract is reel-local tracks.
        XCTAssertEqual(reels[1].track.subtitles.first?.startTime.seconds ?? -1, 2,
                       accuracy: 0.05)
        let request = DCPPackageWriter.Request(
            packageName: name,
            contentKind: "test",
            standard: standard,
            sourceComposition: ov,
            mediaMode: .reference,
            versions: [DCPPackageWriter.SubtitleVersion(cplName: name, reels: reels)],
            frameRate: .fps24)
        return try DCPPackageWriter.write(request, into: outputDir).packageURL
    }

    private func cueTimes(fromSMPTESubMXF url: URL) throws -> [(String, Double)] {
        let xml = try MXFKLVReader.extractSubtitleXML(from: url)
        let track = try DCPSMPTEImporter.import(xml).first
        return (track?.subtitles ?? []).map { ($0.plainText, $0.startTime.seconds) }
    }

    func testSMPTEMultiReelWritesReelRelativeTimecodes() throws {
        let packageURL = try writePackage(
            standard: .smpte,
            name: "ReelTime_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV")
        let subMXFs = try FileManager.default.contentsOfDirectory(atPath: packageURL.path)
            .filter { $0.hasSuffix("_sub.mxf") }
        XCTAssertEqual(subMXFs.count, 2, "one timed-text MXF per reel")

        var timesByText: [String: Double] = [:]
        for name in subMXFs {
            for (text, seconds) in try cueTimes(fromSMPTESubMXF:
                    packageURL.appendingPathComponent(name)) {
                timesByText[text] = seconds
            }
        }
        let reelOne = try XCTUnwrap(timesByText["Reel one"])
        let reelTwo = try XCTUnwrap(timesByText["Reel two"])
        XCTAssertEqual(reelOne, 2, accuracy: 0.05)
        XCTAssertEqual(reelTwo, 2, accuracy: 0.05,
                       "SMPTE reel-2 TimeIn must be reel-relative — 2 s into "
                       + "the reel, NOT the reel's 10 s start plus 2 s")
    }

    func testInterOpMultiReelKeepsReelRelativeTimecodes() throws {
        let packageURL = try writePackage(
            standard: .interop,
            name: "ReelTime_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_IOP_OV")
        let subXMLs = try FileManager.default.subpathsOfDirectory(atPath: packageURL.path)
            .filter { $0.hasSuffix("_sub.xml") }
        XCTAssertEqual(subXMLs.count, 2, "one CineCanvas XML per reel")

        var timesByText: [String: Double] = [:]
        for name in subXMLs {
            let data = try Data(contentsOf: packageURL.appendingPathComponent(name))
            let track = try DCPInterOpImporter.import(data).first
            for sub in track?.subtitles ?? [] {
                timesByText[sub.plainText] = sub.startTime.seconds
            }
        }
        let reelTwo = try XCTUnwrap(timesByText["Reel two"])
        XCTAssertEqual(reelTwo, 2, accuracy: 0.05,
                       "InterOp CineCanvas stays reel-relative")
    }

    /// No cue may be written past the end of the reel that carries it. This is
    /// the property ClairMeta checks, and the one a composition offset breaks
    /// for every cue in the last reel's tail.
    func testNoCueIsWrittenPastItsReelEnd() throws {
        let packageURL = try writePackage(
            standard: .smpte,
            name: "ReelTime_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV")
        let subMXFs = try FileManager.default.contentsOfDirectory(atPath: packageURL.path)
            .filter { $0.hasSuffix("_sub.mxf") }
        for name in subMXFs {
            let xml = try MXFKLVReader.extractSubtitleXML(
                from: packageURL.appendingPathComponent(name))
            let track = try XCTUnwrap(DCPSMPTEImporter.import(xml).first)
            for cue in track.subtitles {
                XCTAssertLessThanOrEqual(cue.endTime.seconds, 10.0,
                    "\(cue.plainText) ends at \(cue.endTime.seconds) s, past its 10 s reel")
            }
        }
    }

    /// Round trip through our own reader: the reel-2 track comes back
    /// reel-local, because that is what the file already says — the reader
    /// applies no offset of its own.
    func testSMPTEMultiReelImportKeepsReelLocalTimes() throws {
        let packageURL = try writePackage(
            standard: .smpte,
            name: "ReelTime_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV")
        let reimported = try DCPPackageReader.read(packageURL: packageURL)
        XCTAssertEqual(reimported.composition.reels.count, 2)

        let reelTwoTrack = try XCTUnwrap(reimported.tracks.first {
            $0.subtitles.contains { $0.plainText == "Reel two" }
        })
        XCTAssertEqual(reelTwoTrack.metadata[DCPPackageReader.reelLocalMetadataKey], "1")
        let cue = try XCTUnwrap(reelTwoTrack.subtitles.first {
            $0.plainText == "Reel two"
        })
        XCTAssertEqual(cue.startTime.seconds, 2, accuracy: 0.05,
                       "imported reel-2 cue must be reel-local (the editing model)")
    }

    /// A package written by someone else — reel-relative, as the standard has
    /// it — must import at the times it declares. The reader's old subtraction
    /// was invisible in our own round trip and only showed up here, pulling a
    /// third-party reel 2 one reel-1 duration early.
    func testForeignReelRelativePackageImportsUnshifted() throws {
        let packageURL = try writePackage(
            standard: .smpte,
            name: "ReelTime_TST_F_XX-FR_INT_51_2K_ALS_20260101_ALS_SMPTE_OV")
        // The written reel-2 document IS the foreign case: reel-relative bytes.
        let subMXFs = try FileManager.default.contentsOfDirectory(atPath: packageURL.path)
            .filter { $0.hasSuffix("_sub.mxf") }
        var fileTimes: [String: Double] = [:]
        for name in subMXFs {
            for (text, seconds) in try cueTimes(fromSMPTESubMXF:
                    packageURL.appendingPathComponent(name)) {
                fileTimes[text] = seconds
            }
        }
        let reimported = try DCPPackageReader.read(packageURL: packageURL)
        for track in reimported.tracks {
            for cue in track.subtitles {
                let onDisk = try XCTUnwrap(fileTimes[cue.plainText])
                XCTAssertEqual(cue.startTime.seconds, onDisk, accuracy: 0.05,
                               "\(cue.plainText) must import at the time the file states")
            }
        }
    }
}
