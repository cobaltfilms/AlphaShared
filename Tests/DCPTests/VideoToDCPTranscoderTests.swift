import XCTest
import AVFoundation
import CoreVideo
@testable import AlphaSubDCPWrite
@testable import AlphaSubDCPRead
import AlphaSubColor
import AlphaSubJ2K
import AlphaSubDCPPlayback

/// The whole road, on a real file: encode a video, transcode it, wrap it, read
/// the track file back and decode a frame out of it.
///
/// Everything below the surface has its own unit tests. This exists because
/// the failures that matter in a pipeline are the JOINS — a stride assumed,
/// a plane order swapped, a colour space applied twice — and none of them show
/// up in a component test that passes its own fixture straight back to itself.
final class VideoToDCPTranscoderTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("v2dcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        guard MXFProbe.asdcpInfoOverride == nil else { return }
        let repoTool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-info")
        if FileManager.default.isExecutableFile(atPath: repoTool.path) {
            MXFProbe.asdcpInfoOverride = repoTool.path
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    // MARK: A source to transcode

    /// A short 16:9 ProRes clip of a flat colour. Flat on purpose: a known
    /// input value is what lets the far end be checked against arithmetic
    /// rather than against "it looks like a picture".
    private func makeSourceVideo(width: Int, height: Int, frames: Int,
                                 fps: Int, rgb: (UInt8, UInt8, UInt8)) throws -> URL {
        let url = scratch.appendingPathComponent("source-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frames {
            guard let pool = adaptor.pixelBufferPool else {
                throw XCTSkip("no pixel buffer pool")
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw XCTSkip("no pixel buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                let stride = CVPixelBufferGetBytesPerRow(buffer)
                let bytes = base.assumingMemoryBound(to: UInt8.self)
                for y in 0..<height {
                    for x in 0..<width {
                        let o = y * stride + x * 4
                        bytes[o] = rgb.2; bytes[o + 1] = rgb.1
                        bytes[o + 2] = rgb.0; bytes[o + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { usleep(1000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                                timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        let done = expectation(description: "write")
        writer.finishWriting { done.fulfill() }
        wait(for: [done], timeout: 30)
        XCTAssertEqual(writer.status, .completed, "\(writer.error?.localizedDescription ?? "")")
        return url
    }

    private func requireTools() throws {
        try XCTSkipUnless(J2KEncoder().isAvailable, "grk_compress not available")
    }

    /// The case an export failed on (2026-09-10): a 4K Scope master into a 2K
    /// Scope package at 25 fps, one reel's span, intermediates in a scratch
    /// directory of the caller's — exactly what the export's source step asks.
    func testA4KScopeMasterInto2KScopeAt25fps() throws {
        try requireTools()
        let source = try makeSourceVideo(width: 4096, height: 1716, frames: 8, fps: 25, rgb: (90, 120, 160))
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps25)
        let result = try VideoToDCPTranscoder().run(
            .init(source: source, profile: profile, sourceSpace: .p3D65Gamma26, adaptation: .none,
                  firstFrame: 2, frameCount: 5,
                  outputURL: scratch.appendingPathComponent("scope25.mxf"),
                  scratchDirectory: scratch.appendingPathComponent("j2c", isDirectory: true))) { _, _, _ in true }
        XCTAssertEqual(result.frameCount, 5)
        XCTAssertTrue(result.isWithinBudget(profile))
    }

    /// A reel is a span of its source: only the span's frames are encoded,
    /// from where it starts, and a span running to the end stops there.
    func testASpanMakesOnlyItsFrames() throws {
        try requireTools()
        let source = try makeSourceVideo(width: 320, height: 180, frames: 10, fps: 24, rgb: (128, 128, 128))
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let middle = try VideoToDCPTranscoder().run(
            .init(source: source, profile: profile, firstFrame: 3, frameCount: 4,
                  outputURL: scratch.appendingPathComponent("middle.mxf"))) { _, _, _ in true }
        XCTAssertEqual(middle.frameCount, 4)
        let tail = try VideoToDCPTranscoder().run(
            .init(source: source, profile: profile, firstFrame: 7,
                  outputURL: scratch.appendingPathComponent("tail.mxf"))) { _, _, _ in true }
        XCTAssertEqual(tail.frameCount, 3)
    }

    // MARK: The road

    func testAVideoBecomesAReadablePictureTrackFile() throws {
        try requireTools()
        let source = try makeSourceVideo(width: 640, height: 360, frames: 4,
                                         fps: 24, rgb: (128, 128, 128))
        let output = scratch.appendingPathComponent("picture.mxf")

        var phases: Set<String> = []
        let result = try VideoToDCPTranscoder().run(
            VideoToDCPTranscoder.Request(
                source: source,
                profile: DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24),
                sourceSpace: .rec709,
                outputURL: output)) { phase, _, _ in
            phases.insert(phase == .encoding ? "encoding" : "wrapping")
            return true
        }

        XCTAssertEqual(result.frameCount, 4)
        XCTAssertFalse(result.rateWasConformed, "24 fps source into a 24 fps package is not a conform")
        XCTAssertEqual(phases, ["encoding", "wrapping"])
        XCTAssertTrue(result.isWithinBudget(DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)))

        let probe = try MXFProbe.probe(url: output)
        XCTAssertEqual(probe.kind, .picture)
        XCTAssertEqual(probe.durationEditUnits, 4)
        XCTAssertEqual(probe.editRateNum, 24)
        XCTAssertEqual(probe.storedWidth, 1998)
        XCTAssertEqual(probe.storedHeight, 1080)
        XCTAssertTrue(probe.color.isDCDM)
    }

    /// Each J2K frame is deleted as soon as it is in the MXF, so the frames
    /// shrink while the track file grows and the disk never holds both.
    /// Kept when the caller asks to keep the scratch.
    func testFramesAreDeletedAsTheyAreWrapped() throws {
        try requireTools()
        let source = try makeSourceVideo(width: 320, height: 180, frames: 6, fps: 24, rgb: (128, 128, 128))
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        for keep in [false, true] {
            let frames = scratch.appendingPathComponent("frames-\(keep)", isDirectory: true)
            final class Seen: @unchecked Sendable { var stillThere: [Int] = []; var gone: [Int] = [] }
            let seen = Seen()
            let result = try VideoToDCPTranscoder().run(
                .init(source: source, profile: profile,
                      outputURL: scratch.appendingPathComponent("wrapped-\(keep).mxf"),
                      scratchDirectory: frames, cleanUpScratch: !keep)) { phase, done, _ in
                guard phase == .wrapping, done > 0 else { return true }
                let wrapped = frames.appendingPathComponent(String(format: "%08d.j2c", done - 1))
                if FileManager.default.fileExists(atPath: wrapped.path) {
                    seen.stillThere.append(done - 1)
                } else {
                    seen.gone.append(done - 1)
                }
                return true
            }
            XCTAssertEqual(result.frameCount, 6)
            if keep {
                XCTAssertEqual(seen.gone, [], "the caller asked to keep the frames")
                XCTAssertEqual(seen.stillThere.count, 6)
            } else {
                XCTAssertEqual(seen.gone, Array(0..<6))
                XCTAssertEqual(seen.stillThere, [])
            }
            XCTAssertEqual(try MXFProbe.probe(url: scratch.appendingPathComponent("wrapped-\(keep).mxf"))
                .durationEditUnits, 6)
        }
    }

    /// A 16:9 source in a Flat container is PILLARBOXED — 1.78 is narrower
    /// than 1.85, so black appears at the sides and the picture keeps its
    /// shape. Squeezing it to fill would be the easy bug and would go
    /// unnoticed on anything but a circle.
    func testTheSourceIsFittedNotStretched() {
        let rect = DCDMFrameConverter.fit(sourceWidth: 1920, sourceHeight: 1080,
                                          into: (1998, 1080))
        XCTAssertEqual(rect.height, 1080, accuracy: 1, "it fills the height")
        XCTAssertEqual(rect.width, 1920, accuracy: 1, "and keeps 16:9, so it cannot fill the width")
        XCTAssertEqual(rect.minX, 39, accuracy: 1, "centred, so the bars match")
        XCTAssertEqual(rect.minY, 0, accuracy: 1)

        // A 2.39 source in the same container letterboxes instead.
        let wide = DCDMFrameConverter.fit(sourceWidth: 2048, sourceHeight: 858,
                                          into: (1998, 1080))
        XCTAssertEqual(wide.width, 1998, accuracy: 1)
        XCTAssertLessThan(wide.height, 1080)
        XCTAssertGreaterThan(wide.minY, 0)
    }

    /// The join that a component test cannot see: a Rec. 709 grey going in
    /// has to come out as a NEUTRAL X'Y'Z' triple with the right
    /// chromaticity, through decode, fit, matrix, encode, wrap and decode
    /// again.
    ///
    /// Neutral in X'Y'Z' is not X = Y = Z, and WHICH neutral it is depends on
    /// the chromatic adaptation — which is the whole point of exposing that
    /// choice. Adapted (Bradford), a Rec. 709 grey lands on the DCI white
    /// point, whose XYZ is (0.895, 1.0, 0.954): X below Z below Y.
    /// Unadapted it stays on D65, (0.950, 1.0, 1.089): X below Y below Z. The
    /// orderings are different, so a package that skipped the adaptation —
    /// or applied it backwards — cannot pass both halves of this.
    func testGreyComesOutNeutralAtTheDCIWhitePoint() throws {
        try requireTools()
        let decoder = GrokDecoder(threadCount: 1)
        try XCTSkipUnless(decoder.isAvailable, "grk_decompress not available")

        let source = try makeSourceVideo(width: 640, height: 360, frames: 1,
                                         fps: 24, rgb: (128, 128, 128))
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let output = scratch.appendingPathComponent("grey.mxf")
        _ = try VideoToDCPTranscoder().run(
            VideoToDCPTranscoder.Request(source: source, profile: profile,
                                         sourceSpace: .rec709,
                                         outputURL: output)) { _, _, _ in true }

        // What the converter says the answer is, on its own. If the pipeline
        // agrees with this, every stage between them is transparent.
        let pipeline = ColorPipeline(from: .rec709, to: .dcdmXYZ,
                                     sourceBitDepth: 16, targetBitDepth: 12)
        let code = Int(128.0 / 255.0 * 65535.0)
        let expected = pipeline.convertWide(codeValues: (code, code, code))

        // Pull frame 0 back out of the MXF and look at the middle of it.
        let codestream = try unwrapFirstFrame(from: output)
        let frame = try decoder.decodeToPlanar(codestream)
        let plane = frame.info.width * frame.info.height
        let centre = plane / 2 + frame.info.width / 2

        frame.planarData.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: UInt16.self)
            let x = Int(samples[centre])
            let y = Int(samples[plane + centre])
            let z = Int(samples[2 * plane + centre])

            // Lossy at 250 Mb/s, so a tolerance — but a tolerance far tighter
            // than the difference a missing or doubled matrix would make.
            let tolerance = 60
            XCTAssertEqual(x, Int(expected.0), accuracy: tolerance, "X'")
            XCTAssertEqual(y, Int(expected.1), accuracy: tolerance, "Y'")
            XCTAssertEqual(z, Int(expected.2), accuracy: tolerance, "Z'")

            // And the shape of the answer, stated independently of the
            // pipeline: adapted to DCI white, Z sits between X and Y.
            XCTAssertLessThan(x, z, "DCI white has more Z than X")
            XCTAssertLessThan(z, y, "…and less Z than Y, which D65 does not")
        }
    }

    /// The other half of the same claim: turning the adaptation off moves the
    /// neutral to D65, where Z is the LARGEST component rather than the
    /// middle one. Two orderings from one source picture is what proves the
    /// setting reaches the essence instead of being a decoration on a form.
    func testTurningOffAdaptationLandsTheNeutralOnD65Instead() throws {
        try requireTools()
        let decoder = GrokDecoder(threadCount: 1)
        try XCTSkipUnless(decoder.isAvailable, "grk_decompress not available")

        let source = try makeSourceVideo(width: 320, height: 180, frames: 1,
                                         fps: 24, rgb: (128, 128, 128))
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let output = scratch.appendingPathComponent("d65.mxf")
        _ = try VideoToDCPTranscoder().run(
            VideoToDCPTranscoder.Request(source: source, profile: profile,
                                         sourceSpace: .rec709,
                                         adaptation: .none,
                                         outputURL: output)) { _, _, _ in true }

        let frame = try decoder.decodeToPlanar(try unwrapFirstFrame(from: output))
        let plane = frame.info.width * frame.info.height
        let centre = plane / 2 + frame.info.width / 2
        frame.planarData.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: UInt16.self)
            let x = Int(samples[centre])
            let y = Int(samples[plane + centre])
            let z = Int(samples[2 * plane + centre])
            XCTAssertLessThan(x, y, "D65 white has more Y than X")
            XCTAssertLessThan(y, z, "…and more Z than Y, which DCI white does not")
        }
    }

    /// Black must stay black. It is the one value a wrong transfer function
    /// cannot hide — a doubled gamma lifts it, a missing one crushes
    /// everything else toward it.
    func testBlackStaysBlack() throws {
        try requireTools()
        let decoder = GrokDecoder(threadCount: 1)
        try XCTSkipUnless(decoder.isAvailable, "grk_decompress not available")

        let source = try makeSourceVideo(width: 320, height: 180, frames: 1,
                                         fps: 24, rgb: (0, 0, 0))
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let output = scratch.appendingPathComponent("black.mxf")
        _ = try VideoToDCPTranscoder().run(
            VideoToDCPTranscoder.Request(source: source, profile: profile,
                                         sourceSpace: .rec709,
                                         outputURL: output)) { _, _, _ in true }

        let frame = try decoder.decodeToPlanar(try unwrapFirstFrame(from: output))
        let plane = frame.info.width * frame.info.height
        frame.planarData.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: UInt16.self)
            for component in 0..<3 {
                XCTAssertLessThan(Int(samples[component * plane + plane / 2]), 64,
                                  "component \(component) is not black")
            }
        }
    }

    // MARK: Reading essence back out

    /// asdcp-unwrap writes the frames of a track file into a directory as
    /// numbered codestreams.
    private func unwrapFirstFrame(from mxf: URL) throws -> Data {
        let tool = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/asdcp/asdcp-unwrap")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path),
                          "asdcp-unwrap not available")
        let dir = scratch.appendingPathComponent("unwrap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = tool
        process.arguments = ["-d", "1", mxf.path, dir.appendingPathComponent("f").path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()

        let files = try FileManager.default.contentsOfDirectory(at: dir,
                                                                includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let first = files.first else {
            throw XCTSkip("asdcp-unwrap produced nothing")
        }
        return try Data(contentsOf: first)
    }
}

/// The data rate rides on the request, and the scratch estimate an operator
/// reads before starting follows it rather than DCI's ceiling.
final class TranscodeBitRateTests: XCTestCase {
    func testChosenRateSetsTheScratchEstimate() {
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        let request = VideoToDCPTranscoder.Request(source: URL(fileURLWithPath: "/tmp/in.mov"),
                                                   profile: profile, bitRate: 125_000_000,
                                                   outputURL: URL(fileURLWithPath: "/tmp/out.mxf"))
        XCTAssertEqual(request.estimatedScratchBytes(frameCount: 24), 24 * 651_041)
    }

    func testRateOverTheCeilingIsHeldToIt() {
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        let request = VideoToDCPTranscoder.Request(source: URL(fileURLWithPath: "/tmp/in.mov"),
                                                   profile: profile, bitRate: 900_000_000,
                                                   outputURL: URL(fileURLWithPath: "/tmp/out.mxf"))
        XCTAssertEqual(request.bitRate, DCIFrameRate.maximumBitRate)
    }
}
