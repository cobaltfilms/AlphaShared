import XCTest
@testable import AlphaSubJ2K
import AlphaSubDCPPlayback

/// These run the real `grk_compress` — the bundled one, the same binary that
/// ships, named by path (see `bundledGrok`). An encoder tested only through its argv proves that we can build a
/// command line, which is not the thing that breaks.
final class J2KEncoderTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("j2ktests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    /// Planar X'Y'Z': a horizontal ramp in X, a vertical ramp in Y, a constant
    /// Z. Three planes that cannot be confused with each other, which is the
    /// point — an interleaved/planar mix-up decodes without error and produces
    /// a picture that is simply wrong.
    private func syntheticFrame(width: Int, height: Int, noise: Int = 0) -> Data {
        var samples = [UInt16](repeating: 0, count: width * height * 3)
        let plane = width * height
        // A fixed sequence rather than a random one, so a failure reproduces.
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func jitter() -> Int {
            guard noise > 0 else { return 0 }
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % UInt64(noise))
        }
        func clamp(_ v: Int) -> UInt16 { UInt16(max(0, min(4095, v))) }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                samples[i] = clamp(x * 4095 / max(1, width - 1) + jitter())
                samples[plane + i] = clamp(y * 4095 / max(1, height - 1) + jitter())
                samples[2 * plane + i] = clamp(2048 + jitter())
            }
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Detail dense enough that rate control actually binds. A smooth ramp
    /// compresses to a few kilobytes at any bitrate, so a budget test written
    /// against one proves nothing: all three rates returned the same 12,577
    /// bytes and the ceiling was never approached, let alone enforced.
    private func demandingFrame(width: Int, height: Int) -> Data {
        syntheticFrame(width: width, height: height, noise: 800)
    }

    /// The Grok this checkout ships, named explicitly. A test runner's main
    /// bundle does not carry the package's resource bundles, so the encoder's
    /// own lookup falls through to Homebrew's `grk_compress` — which is how
    /// these tests ran until 2026-11-12, never touching the bundled binary
    /// they exist to vet.
    static let bundledGrok = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/AlphaSubToolBinaries/Resources/grok", isDirectory: true)
    static let bundledCompress = bundledGrok.appendingPathComponent("grk_compress").path
    static let bundledDecompress = bundledGrok.appendingPathComponent("grk_decompress").path

    private func requireEncoder() throws -> J2KEncoder {
        // Missing is a failure, not a skip: a skipped suite is how a broken
        // bundle would ship.
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: Self.bundledCompress),
                      "the bundled grk_compress is missing")
        return J2KEncoder(binaryOverride: Self.bundledCompress, threadCount: 4)
    }

    /// Every other suite builds its encoder and decoder with no override, so
    /// the default lookup has to land on the package's own Grok too — not on
    /// Homebrew's, which is where it went under `swift test` until 2026-11-13.
    func testDefaultLookupFindsTheBundledGrokUnderTest() throws {
        let encoder = try XCTUnwrap(J2KEncoder().resolvedBinary)
        let decoder = try XCTUnwrap(GrokDecoder().resolvedBinary)
        for path in [encoder, decoder] {
            XCTAssertTrue(path.contains("_AlphaSubToolBinaries.bundle/"), path)
        }
    }

    // MARK: Arguments

    private func value(after flag: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Grok's cinema flags ignore `-r`, so the profile is spelled out instead
    /// — and it has to be ALL of it, or the codestream stops being DCI while
    /// still decoding fine.
    func testTwoKSpellsOutProfileThree() {
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps25)
        let args = J2KEncoder().arguments(for: profile, output: URL(fileURLWithPath: "/tmp/x.j2c"))
        XCTAssertFalse(args.contains("-w"), "the cinema flags override -r")
        XCTAssertFalse(args.contains("-x"))
        XCTAssertEqual(value(after: "-Z", in: args), "3", "Profile-3 Rsiz")
        XCTAssertEqual(value(after: "-n", in: args), "6", "five decompositions")
        XCTAssertEqual(value(after: "-b", in: args), "32,32")
        XCTAssertEqual(value(after: "-p", in: args), "CPRL")
        XCTAssertEqual(value(after: "-u", in: args), "C")
        XCTAssertTrue(args.contains("-I"), "the irreversible 9-7 wavelet")
        XCTAssertTrue(args.contains("-X"), "TLM, as the cinema mode writes it")
        XCTAssertTrue(args.contains("1998,1080,3,12,u"))
        XCTAssertTrue(args.contains("rawl"), "input must be planar little-endian raw")
    }

    func testFourKSpellsOutProfileFour() {
        let profile = DCIProfile(container: .k4, aspect: .scope, frameRate: .fps24)
        let args = J2KEncoder().arguments(for: profile, output: URL(fileURLWithPath: "/tmp/x.j2c"))
        XCTAssertEqual(value(after: "-Z", in: args), "4", "Profile-4 Rsiz")
        XCTAssertEqual(value(after: "-n", in: args), "7", "six decompositions")
        XCTAssertEqual(value(after: "-c", in: args)?.components(separatedBy: "],[").count, 7,
                       "one precinct size per resolution")
        XCTAssertTrue(args.contains("4096,1716,3,12,u"))
    }

    /// The ratio is the frame's significant bits over the budget's: 12 bits a
    /// sample, not the 16 they travel in, or every frame comes out a quarter
    /// under the rate asked for.
    func testCompressionRatioFollowsTheChosenRate() {
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        let encoder = J2KEncoder(bitRate: 125_000_000)
        XCTAssertEqual(encoder.frameBudget(for: profile), 651_041)
        XCTAssertEqual(encoder.compressionRatio(for: profile, budget: 651_041),
                       2048.0 * 858 * 36 / (8 * 651_041), accuracy: 0.0001)
    }

    func testRateAboveTheCeilingIsHeldToIt() {
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        XCTAssertEqual(J2KEncoder(bitRate: 400_000_000).frameBudget(for: profile), profile.maximumFrameBytes)
        XCTAssertEqual(J2KEncoder().frameBudget(for: profile), profile.maximumFrameBytes)
        XCTAssertEqual(J2KEncoder(bitRate: 0).bitRate, 1)
    }

    // MARK: Real encodes

    func testFlatFrameEncodesInsideTheDCIBudget() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let out = scratch.appendingPathComponent("flat.j2c")
        let bytes = try encoder.encode(planar: demandingFrame(width: w, height: h),
                                       profile: profile, to: out)
        XCTAssertGreaterThan(bytes, 0)
        XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes,
                                 "a rate-controlled DCI encode must not exceed its own frame budget")
    }

    /// The budget is a function of the frame rate, and the encoder has to
    /// honour the one it was given — a 25 fps package encoded to the 24 fps
    /// ceiling is over bitrate on every frame.
    func testFrameRateChangesTheBudget() throws {
        let encoder = try requireEncoder()
        var sizes: [DCIFrameRate: Int] = [:]
        for rate in [DCIFrameRate.fps24, .fps25, .fps48] {
            let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: rate)
            let (w, h) = profile.size
            let out = scratch.appendingPathComponent("rate-\(rate.value).j2c")
            sizes[rate] = try encoder.encode(planar: demandingFrame(width: w, height: h),
                                             profile: profile, to: out)
            XCTAssertLessThanOrEqual(sizes[rate]!, profile.maximumFrameBytes, "\(rate.value) fps")
        }
        // Rate control is binding here, so a shorter frame interval really
        // does buy fewer bytes.
        XCTAssertGreaterThan(sizes[.fps24]!, sizes[.fps25]!)
        XCTAssertGreaterThan(sizes[.fps25]!, sizes[.fps48]!)
        XCTAssertGreaterThan(sizes[.fps48]!, DCIFrameRate.fps48.maximumFrameBytes / 2,
                             "the test content must be dense enough for the ceiling to bind")
    }

    /// 4K is a different profile (Profile-4: a sixth decomposition and a
    /// progression-order change), so its budget needs its own proof — the 2K
    /// path passing says nothing about it.
    func testFourKAlsoRespectsTheBudget() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k4, aspect: .full, frameRate: .fps24)
        let (w, h) = profile.size
        let out = scratch.appendingPathComponent("4k.j2c")
        let bytes = try encoder.encode(planar: demandingFrame(width: w, height: h),
                                       profile: profile, to: out)
        XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
        XCTAssertGreaterThan(bytes, profile.maximumFrameBytes / 2,
                             "4K detail should be pressing against its ceiling, not far under it")

        let head = try Data(contentsOf: out).prefix(16)
        let rsiz = (UInt16(head[6]) << 8) | UInt16(head[7])
        XCTAssertEqual(rsiz, 4, "4K DCI is JPEG2000 Profile-4")
    }

    /// Rsiz in the SIZ marker is what tells a server this is a DCI codestream.
    /// Profile-3 is 2K, Profile-4 is 4K.
    func testCodestreamCarriesTheCinemaProfileMarker() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let (w, h) = profile.size
        let data = try encoder.encode(planar: syntheticFrame(width: w, height: h), profile: profile)

        XCTAssertEqual([UInt8](data.prefix(2)), [0xff, 0x4f], "SOC marker")
        XCTAssertEqual([UInt8](data[2..<4]), [0xff, 0x51], "SIZ marker")
        let rsiz = (UInt16(data[6]) << 8) | UInt16(data[7])
        XCTAssertEqual(rsiz, 3, "2K DCI is JPEG2000 Profile-3")

        let xsiz = data[8...11].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let ysiz = data[12...15].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        XCTAssertEqual(Int(xsiz), w)
        XCTAssertEqual(Int(ysiz), h)

        // TLM, before the first tile-part: the cinema mode wrote one, and a
        // server finds its tile-parts through it.
        let firstTilePart = data.range(of: Data([0xff, 0x90]))?.lowerBound ?? data.endIndex
        XCTAssertNotNil(data[..<firstTilePart].range(of: Data([0xff, 0x55])), "TLM in the main header")
    }

    /// A chosen rate binds the way the ceiling does: close under it, never over.
    func testChosenRateIsHitAndNeverExceeded() throws {
        _ = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        let (w, h) = profile.size
        let frame = demandingFrame(width: w, height: h)
        for mbps in [125, 50] {
            let encoder = J2KEncoder(binaryOverride: Self.bundledCompress, threadCount: 4,
                                     bitRate: mbps * 1_000_000)
            let budget = encoder.frameBudget(for: profile)
            let bytes = try encoder.encode(planar: frame, profile: profile,
                                           to: scratch.appendingPathComponent("rate-\(mbps).j2c"))
            XCTAssertLessThanOrEqual(bytes, budget, "\(mbps) Mb/s")
            XCTAssertGreaterThan(bytes, budget * 9 / 10, "\(mbps) Mb/s should press against its budget")
        }
    }

    /// The one that matters most: encode planes X, Y, Z and get back planes
    /// X, Y, Z, in that order, at 12 bits. Grok's raw reader is PLANAR — this
    /// was established against the tool, and if a future version changed it
    /// the picture would come out colour-scrambled with no error anywhere.
    func testPlanarOrderSurvivesAnEncodeDecodeRoundTrip() throws {
        let encoder = try requireEncoder()
        let decoder = GrokDecoder(binaryOverride: Self.bundledDecompress, threadCount: 1)
        try XCTSkipUnless(decoder.isAvailable, "grk_decompress not available")

        // Small enough to keep the test quick; the round trip does not care
        // about the DCI geometry, only about component order and depth.
        let profile = DCIProfile(container: .k2, aspect: .full, frameRate: .fps24)
        let (w, h) = profile.size
        let source = syntheticFrame(width: w, height: h)
        let codestream = try encoder.encode(planar: source, profile: profile)

        let decoded = try decoder.decodeToPlanar(codestream)
        XCTAssertEqual(decoded.info.width, w)
        XCTAssertEqual(decoded.info.height, h)
        XCTAssertEqual(decoded.info.componentCount, 3)

        let plane = w * h
        decoded.planarData.withUnsafeBytes { raw in
            let out = raw.bindMemory(to: UInt16.self)
            XCTAssertGreaterThanOrEqual(out.count, plane * 3)
            // Corners of each plane, at a tolerance that allows for the 9-7
            // wavelet and rate control: this asks whether the planes are in
            // the right ORDER, not whether the codec is lossless.
            let tolerance = 96
            XCTAssertEqual(Int(out[0]), 0, accuracy: tolerance, "X plane, left edge")
            XCTAssertEqual(Int(out[w - 1]), 4095, accuracy: tolerance, "X plane, right edge")
            XCTAssertEqual(Int(out[plane]), 0, accuracy: tolerance, "Y plane, top edge")
            XCTAssertEqual(Int(out[plane + (h - 1) * w]), 4095, accuracy: tolerance, "Y plane, bottom edge")
            XCTAssertEqual(Int(out[2 * plane]), 2048, accuracy: tolerance, "Z plane is flat")
            XCTAssertEqual(Int(out[2 * plane + plane / 2]), 2048, accuracy: tolerance, "Z plane is flat")
        }
    }

    /// The test that catches a broken ENCODER rather than a broken argv: a
    /// lightly grainy flat field with a hard-edged disc, encoded at DCI's
    /// ceiling and decoded back, has to come back within a few codes
    /// everywhere. Grok 20.3.7's lossy path failed exactly here — ripples up
    /// to 515 codes around every edge and a 36 dB ceiling at any rate, in
    /// cinema mode too — while the corner check above passed and every
    /// picture made from a video shipped damaged (2026-09-10). Upstream fixed
    /// it in 20.4.2.
    func testLossyEncodeKeepsHardEdgesIntact() throws {
        let encoder = try requireEncoder()
        let decoder = GrokDecoder(binaryOverride: Self.bundledDecompress, threadCount: 1)
        try XCTSkipUnless(decoder.isAvailable, "grk_decompress not available")
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let plane = w * h
        var samples = [UInt16](repeating: 0, count: plane * 3)
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for y in 0..<h {
            for x in 0..<w {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                let grain = Int(seed % 9) - 4
                let dx = x - w / 2, dy = y - h / 2
                let base = dx * dx + dy * dy < 300 * 300 ? 300 : 2600
                let value = UInt16(max(0, min(4095, base + grain)))
                let i = y * w + x
                samples[i] = value; samples[plane + i] = value; samples[2 * plane + i] = value
            }
        }
        let source = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        let decoded = try decoder.decodeToPlanar(try encoder.encode(planar: source, profile: profile))

        var squared = 0.0
        var worst = 0
        decoded.planarData.withUnsafeBytes { raw in
            let out = raw.bindMemory(to: UInt16.self)
            for i in plane..<(2 * plane) {
                let error = abs(Int(out[i]) - Int(samples[i]))
                squared += Double(error * error)
                worst = max(worst, error)
            }
        }
        let psnr = 10 * log10(4095.0 * 4095.0 / max(squared / Double(plane), 1e-9))
        XCTAssertGreaterThan(psnr, 55, "a 250 Mb/s encode of this frame is near-lossless; \(psnr) dB means the encoder damages it")
        XCTAssertLessThanOrEqual(worst, 64, "a hard edge must not ripple")
    }

    func testWrongSizedFrameIsRejectedBeforeTheSubprocess() throws {
        let encoder = J2KEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        XCTAssertThrowsError(try encoder.encode(planar: Data(count: 128), profile: profile)) { error in
            guard case J2KEncoder.EncodeError.sourceSizeMismatch = error else {
                return XCTFail("expected a size mismatch, got \(error)")
            }
        }
    }
}
