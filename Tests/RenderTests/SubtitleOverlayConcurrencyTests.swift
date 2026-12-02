import XCTest
import CoreGraphics
import AlphaSubCore
@testable import AlphaSubRender

/// AlphaDCP 1.2.2 crashed exporting a DCP with burned-in subtitles
/// (2026-09-11): EXC_BAD_ACCESS in objc_retain inside
/// SubtitleOverlayProvider.overlay(at:). The DCP export composes frames on one
/// worker thread per core, and every worker asks the same provider for its
/// overlay; the provider's one-cue cache (a key and a CGImage) had no lock, so
/// one worker released the cached image while another was retaining it.
///
/// Many threads ask at once across short cues, as the workers do. Run under
/// Thread Sanitizer to see the race without waiting for a crash.
final class SubtitleOverlayConcurrencyTests: XCTestCase {

    private func timecode(_ frame: Int) -> Timecode {
        Timecode(h: frame / 86_400, m: (frame / 1_440) % 60, s: (frame / 24) % 60, f: frame % 24,
                 frameRate: .fps24)
    }

    func testWorkersAskingAtOnceGetTheirCuesWithoutRacing() throws {
        let preset = try XCTUnwrap(PresetCatalog.builtIn.first { $0.id == "prores-422" })
        var job = VideoExportJob(sourceURL: URL(fileURLWithPath: "/dev/null"),
                                 outputURL: FileManager.default.temporaryDirectory.appendingPathComponent("unused.mov"),
                                 preset: preset)
        // 200 cues, two frames each, back to back: the cache changes constantly.
        let subtitles = (0..<200).map { i in
            Subtitle(startTime: timecode(i * 2), endTime: timecode(i * 2 + 2),
                     textBlocks: [TextBlock(plainText: "Cue \(i)")])
        }
        var track = Track(name: "T", subtitles: subtitles)
        track.frameRate = .fps24
        job.burnInTrack = track
        let provider = SubtitleOverlayProvider(job: job, pixelSize: CGSize(width: 640, height: 360),
                                               naturalSize: CGSize(width: 640, height: 360),
                                               activePictureRect: nil)

        let missing = ManagedAtomicCounter()
        DispatchQueue.concurrentPerform(iterations: 4_000) { i in
            let frame = (i * 7) % 400            // scattered, as ten workers would be
            if provider.overlay(at: (Double(frame) + 0.5) / 24) == nil { missing.increment() }
        }
        XCTAssertEqual(missing.value, 0, "every frame lies inside a cue, so every frame has an overlay")
    }
}

/// A counter the concurrent iterations can share.
private final class ManagedAtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
