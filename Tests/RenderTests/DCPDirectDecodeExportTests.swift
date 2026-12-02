import XCTest
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubDCPExport
@testable import AlphaSubRender

/// Regression test for the export deadlock of 2026-08-17: a DCP video export
/// stayed at 0% with no CPU/GPU activity. Two thread-pool starvation faults
/// compounded: `GrokDecoder.runGrok` drained the child's stdout via
/// `DispatchQueue.global.async` while every cooperative-pool thread was parked
/// in its synchronous stderr read (the drain block never got a thread, the
/// child blocked writing to a full stdout pipe, no frame ever decoded), and
/// the export decoded on ALL cores so AVFoundation's CoreMedia machinery
/// starved the same way mid-export. This drives the REAL direct-decode path
/// (DCPExportSourceAdapter → engine) against a real DCP package and fails if
/// no encoding progress arrives within 60 s.
final class DCPDirectDecodeExportTests: XCTestCase {

    private var packageURL: URL? {
        let candidates = [
            PrivateFixtures.fixture("reels-smpte-ov").path,
            PrivateFixtures.fixture("feature-smpte-ov").path,
        ]
        // A package whose MXFs were deleted to free space still has its
        // ASSETMAP; it is not a sample any more (2026-10-05).
        let fm = FileManager.default
        return candidates.map(URL.init(fileURLWithPath:))
            .first { url in
                let hasMap = fm.fileExists(atPath: url.appendingPathComponent("ASSETMAP.xml").path)
                    || fm.fileExists(atPath: url.appendingPathComponent("ASSETMAP").path)
                let hasMedia = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? [])
                    .contains { $0.lowercased().hasSuffix(".mxf") }
                return hasMap && hasMedia
            }
    }

    func testRealDCPExportProgresses() async throws {
        guard let pkg = packageURL else {
            throw XCTSkip(PrivateFixtures.skipMessage("reels-smpte-ov", in: PrivateFixtures.fixturesVariable))
        }
        let result = try DCPPackageReader.read(packageURL: pkg)
        let comp = result.composition

        let adapter = try await DCPExportSourceAdapter(
            composition: comp, contentKeys: result.contentKeys, colorSpace: .rec709)

        guard var preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-422" }) else {
            throw XCTSkip("prores-422 preset missing")
        }
        preset.subtitleDefault = .none
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-repro-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        var job = VideoExportJob(sourceURL: adapter.audioURL ?? out, outputURL: out, preset: preset)
        job.dcpSource = adapter

        final class Box: @unchecked Sendable {
            var sawEncodingProgress = false
        }
        let box = Box()

        let engine = VideoExportEngine()
        let runTask = Task {
            try await engine.run(job) { p in
                if p.phase == .encoding && p.fraction > 0 { box.sawEncodingProgress = true }
            }
        }

        // Poll: return as soon as frames are being encoded; cancel after 60 s.
        for _ in 0..<60 where !box.sawEncodingProgress {
            try await Task.sleep(for: .seconds(1))
        }
        runTask.cancel()
        _ = try? await runTask.value

        XCTAssertTrue(box.sawEncodingProgress,
                      "export produced no encoding progress within 60 s — the pipe-drain deadlock is back")
    }

    /// Memory twin of the deadlock regression: the export's decode workers are
    /// bare Threads with no autorelease pool of their own, and the per-frame
    /// compose path (CIImage / CIContext.render / Metal textures) autoreleases
    /// megabytes per frame — measured at tens of GB over a feature export
    /// before the per-frame `autoreleasepool` went in (2026-08-17). Encodes
    /// for 20 s and asserts the footprint stays bounded.
    func testRealDCPExportDoesNotLeak() async throws {
        guard let pkg = packageURL else {
            throw XCTSkip(PrivateFixtures.skipMessage("reels-smpte-ov", in: PrivateFixtures.fixturesVariable))
        }
        let result = try DCPPackageReader.read(packageURL: pkg)
        let adapter = try await DCPExportSourceAdapter(
            composition: result.composition, contentKeys: result.contentKeys, colorSpace: .rec709)

        guard var preset = PresetCatalog.builtIn.first(where: { $0.id == "prores-422" }) else {
            throw XCTSkip("prores-422 preset missing")
        }
        preset.subtitleDefault = .none
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-repro-mem-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: out) }
        var job = VideoExportJob(sourceURL: adapter.audioURL ?? out, outputURL: out, preset: preset)
        job.dcpSource = adapter
        // Force the compose path on every frame (a watermark defeats the
        // pass-through shortcut): the leak lived in the per-frame CI/Metal
        // work on the worker threads, so a pass-through export proves nothing.
        job.watermark = WatermarkOptions()

        final class Box: @unchecked Sendable {
            var framesWritten = 0
        }
        let box = Box()
        let baseline = Self.physFootprint()
        let engine = VideoExportEngine()
        let runTask = Task {
            try await engine.run(job) { p in
                if p.phase == .encoding { box.framesWritten = max(box.framesWritten, p.framesWritten) }
            }
        }
        try await Task.sleep(for: .seconds(10))
        let midway = Self.physFootprint()
        try await Task.sleep(for: .seconds(10))
        let footprint = Self.physFootprint()
        runTask.cancel()
        _ = try? await runTask.value

        print("MEMCHECK: \(box.framesWritten) frames in 20 s, footprint "
            + "\(midway / 1_000_000) MB @10 s → \(footprint / 1_000_000) MB @20 s "
            + "(baseline \(baseline / 1_000_000) MB)")
        // Signed: a footprint that SHRANK between the two samples is the
        // healthy case, and `UInt64` subtraction traps on it — the leak test
        // crashed the whole suite with "arithmetic overflow" exactly when the
        // export was behaving.
        let sinceBaseline = Int64(footprint) - Int64(baseline)
        let sinceMidway = Int64(footprint) - Int64(midway)
        XCTAssertGreaterThan(box.framesWritten, 100, "export barely encoded — not a meaningful leak check")
        XCTAssertLessThan(sinceBaseline, 3_000_000_000,
                          "export leaked: footprint grew past 3 GB during the encode")
        XCTAssertLessThan(sinceMidway, 500_000_000,
                          "footprint still growing past the steady state — per-frame leak")
    }

    /// Resident memory of this process, via task_info.
    private static func physFootprint() -> UInt64 {
        var info = task_basic_info_64()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info_64>.size / MemoryLayout<natural_t>.size)
        let kerr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO_64), intPtr, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return info.resident_size
    }
}
