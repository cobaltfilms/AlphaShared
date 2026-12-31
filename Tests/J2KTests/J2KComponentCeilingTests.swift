import XCTest
@testable import AlphaSubJ2K

/// DCI's second ceiling: 200 Mb/s for any one colour component, next to the
/// 250 Mb/s of the frame. A picture that lives in one component — black and
/// white, or close to it — is the one that meets it, and `-r` does not know
/// about it: a feature exported at 250 Mb/s came back from QC with 49 frames
/// 3 to 11 bytes over (2026-12-30), and the same frames at 25 fps would have
/// been 40,000 over.
///
/// These run the bundled `grk_compress`, like `J2KEncoderTests`.
final class J2KComponentCeilingTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("j2kcomponent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func requireEncoder() throws -> J2KEncoder {
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: J2KEncoderTests.bundledCompress),
                      "the bundled grk_compress is missing")
        return J2KEncoder(binaryOverride: J2KEncoderTests.bundledCompress, threadCount: 4)
    }

    /// A fixed sequence rather than a random one, so a failure reproduces.
    private struct Noise {
        var seed: UInt64
        mutating func next() -> Int {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Int(seed % 4096)
        }
    }

    /// Dense detail with no colour: the same noise in X, Y and Z, so all of
    /// it lands in one component of the codestream and next to nothing in
    /// the two others. `colour` mixes a second noise into Y and Z, for a
    /// frame whose largest component is over the ceiling while the others
    /// still hold something to give up.
    private func greyFrame(width: Int, height: Int, colour: Double = 0) -> Data {
        let plane = width * height
        var samples = [UInt16](repeating: 0, count: plane * 3)
        var grey = Noise(seed: 0x2545F4914F6CDD1D), other = Noise(seed: 0x9E3779B97F4A7C15)
        for i in 0..<plane {
            let g = Double(grey.next()), o = Double(other.next())
            samples[i] = UInt16(g)
            samples[plane + i] = UInt16(g * (1 - colour) + o * colour)
            samples[2 * plane + i] = UInt16(g * (1 - colour / 2) + (4095 - o) * colour / 2)
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// A 4K frame with nothing in it that a 2K frame does not hold: grey
    /// noise at half the size, enlarged smoothly. Its 2K portion is then
    /// nearly the whole codestream, as it is for a 2K master delivered in 4K.
    private func enlargedGreyFrame(width: Int, height: Int) -> Data {
        let w2 = width / 2 + 1, h2 = height / 2 + 1
        var small = [Int](repeating: 0, count: w2 * h2)
        var noise = Noise(seed: 0x2545F4914F6CDD1D)
        for i in small.indices { small[i] = noise.next() }
        let plane = width * height
        var samples = [UInt16](repeating: 0, count: plane * 3)
        for y in 0..<height {
            for x in 0..<width {
                let a = small[(y / 2) * w2 + x / 2]
                let b = small[(y / 2) * w2 + x / 2 + x % 2]
                let c = small[(y / 2 + y % 2) * w2 + x / 2]
                let d = small[(y / 2 + y % 2) * w2 + x / 2 + x % 2]
                let v = UInt16((a + b + c + d) / 4)
                let i = y * width + x
                samples[i] = v; samples[plane + i] = v; samples[2 * plane + i] = v
            }
        }
        return samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// One run of the tool with the encoder's own arguments and nothing
    /// after it: what the frame comes out as before anything is checked.
    private func unchecked(_ encoder: J2KEncoder, _ frame: Data, _ profile: DCIProfile, name: String) throws -> Data {
        let out = scratch.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: J2KEncoderTests.bundledCompress)
        process.arguments = encoder.arguments(for: profile, output: out)
        let input = Pipe()
        process.standardInput = input
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: frame)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try Data(contentsOf: out)
    }

    // MARK: The ceiling itself

    func testTheComponentCeilingIsTwoHundredMegabitsAtEveryFrameRate() {
        let expected: [DCIFrameRate: Int] = [.fps24: 1_041_666, .fps25: 1_000_000, .fps30: 833_333,
                                            .fps48: 520_833, .fps50: 500_000, .fps60: 416_666]
        for (rate, bytes) in expected {
            XCTAssertEqual(rate.maximumComponentBytes, bytes, "\(rate.value) fps")
            let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: rate)
            // The picture's own data rate does not move it.
            XCTAssertEqual(J2KEncoder(bitRate: 100_000_000).componentBudget(for: profile), bytes)
            XCTAssertEqual(J2KEncoder().componentBudget(for: profile), bytes)
        }
    }

    // MARK: Reading a codestream

    /// The sizes read have to be the tile-parts', all of them: with the main
    /// header before them and EOC after, they are the whole file.
    func testTilePartsAccountForTheWholeCodestream() throws {
        let encoder = try requireEncoder()
        for (container, parts) in [(DCIContainer.k2, 3), (.k4, 6)] {
            let profile = DCIProfile(container: container, aspect: .flat, frameRate: .fps24)
            let (w, h) = profile.size
            let data = try encoder.encode(planar: greyFrame(width: w, height: h, colour: 0.4), profile: profile)
            let sizes = J2KEncoder.tilePartBytes(of: data)
            XCTAssertEqual(sizes.count, parts, "\(container)")
            let firstSOT = try XCTUnwrap(data.range(of: Data([0xff, 0x90, 0x00, 0x0a]))?.lowerBound)
            XCTAssertEqual(firstSOT + sizes.reduce(0, +) + 2, data.count,
                           "main header, tile-parts and EOC are the file (\(container))")
            XCTAssertEqual(J2KEncoder.componentBytes(of: data), Array(sizes.prefix(3)))
        }
    }

    func testSomethingThatIsNotACinemaCodestreamHasNoComponents() {
        XCTAssertNil(J2KEncoder.componentBytes(of: Data()))
        XCTAssertNil(J2KEncoder.componentBytes(of: Data([0xff, 0x4f, 0xff])))
        XCTAssertNil(J2KEncoder.componentBytes(of: Data(repeating: 0x41, count: 4096)))
        // A header that never reaches a tile-part, and one whose first
        // tile-part claims less than its own marker segment.
        XCTAssertNil(J2KEncoder.componentBytes(of: Data([0xff, 0x4f, 0xff, 0x51, 0x00, 0x04, 0x00, 0x00])))
        XCTAssertNil(J2KEncoder.componentBytes(of: Data([0xff, 0x4f, 0xff, 0x90, 0x00, 0x0a, 0, 0, 0, 0, 0, 3, 0, 1, 0, 0])))
    }

    /// A tile-part that says it is longer than the data left is not counted
    /// as a component of that size: the frame is answered for by its size
    /// alone, not encoded again and again against a length nothing holds.
    func testATilePartRunningPastTheDataIsNotAComponent() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let whole = try unchecked(encoder, greyFrame(width: w, height: h, colour: 0.9), profile, name: "whole.j2c")
        let sizes = J2KEncoder.tilePartBytes(of: whole)
        XCTAssertEqual(sizes.count, 3)
        // Cut inside the third tile-part.
        XCTAssertNil(J2KEncoder.componentBytes(of: whole.prefix(whole.count - sizes[2] / 2)))
        XCTAssertEqual(J2KEncoder.tilePartBytes(of: whole.prefix(whole.count - sizes[2] / 2)), [])
        // The third one's length written as 0xFFFFFFFF.
        var lying = [UInt8](whole)
        let thirdSOT = whole.count - 2 - sizes[2]
        XCTAssertEqual([lying[thirdSOT], lying[thirdSOT + 1]], [0xff, 0x90])
        for k in 6..<10 { lying[thirdSOT + k] = 0xff }
        XCTAssertNil(J2KEncoder.componentBytes(of: Data(lying)))
    }

    // MARK: Real encodes

    /// At 24 fps the tool aims a lone component at the ceiling and lands
    /// either side of it. Whatever side, what `encode` returns is under —
    /// and still close to it, not a frame thrown away.
    func testAGreyFrameKeepsItsComponentUnderTheCeilingAt24() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let out = scratch.appendingPathComponent("grey-24.j2c")
        let bytes = try encoder.encode(planar: greyFrame(width: w, height: h), profile: profile, to: out)
        let components = try XCTUnwrap(J2KEncoder.componentBytes(of: Data(contentsOf: out)))
        XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
        XCTAssertLessThanOrEqual(components.max()!, 1_041_666)
        XCTAssertGreaterThan(components.max()!, 1_041_666 * 97 / 100,
                             "the test frame must press against the component ceiling")
    }

    /// The case found: a component a few bytes over, at 24 fps — 3 to 11
    /// bytes on 49 frames of a feature. Which frames the tool lands over on
    /// cannot be had on demand (this one comes out under), so the ceiling
    /// is put 4 bytes under what the tool makes of it: the same miss, and
    /// the frame must be encoded again to end under.
    func testAComponentAFewBytesOverAt24IsEncodedAgainToEndUnder() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let frame = greyFrame(width: w, height: h)
        let raw = try unchecked(encoder, frame, profile, name: "raw-24.j2c")
        let rawLargest = try XCTUnwrap(J2KEncoder.componentBytes(of: raw)?.max())
        let limit = rawLargest - 4

        let out = scratch.appendingPathComponent("over-24.j2c")
        let bytes = try encoder.encode(planar: frame, profile: profile, to: out, componentLimit: limit)
        let data = try Data(contentsOf: out)
        let largest = try XCTUnwrap(J2KEncoder.componentBytes(of: data)?.max())
        XCTAssertNotEqual(data, raw, "the first answer was over: it is not the one kept")
        XCTAssertLessThanOrEqual(largest, limit)
        XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
        XCTAssertGreaterThan(largest, limit * 98 / 100, "a few bytes over costs a fraction of a percent, not more")
    }

    /// A frame that cannot be brought under says which ceiling it missed:
    /// the component's size against the component's ceiling, in those words.
    func testAComponentThatCannotFitSaysSo() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let out = scratch.appendingPathComponent("never.j2c")
        XCTAssertThrowsError(try encoder.encode(planar: greyFrame(width: w, height: h), profile: profile,
                                                to: out, componentLimit: 1)) { error in
            guard case J2KEncoder.EncodeError.componentOverBudget(let bytes, let limit) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(limit, 1)
            XCTAssertGreaterThan(bytes, 1)
            XCTAssertTrue(error.localizedDescription.contains("component"), error.localizedDescription)
        }
    }

    /// A frame that misses a ceiling is encoded again, up to six times, and
    /// a cancelled export used to wait for every one of them. The question is
    /// asked between two tries of a frame — never before the first, which
    /// the caller has just answered for.
    func testCancellingIsLookedAtBetweenTheTriesOfOneFrame() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps24)
        let (w, h) = profile.size
        let frame = greyFrame(width: w, height: h)
        // A ceiling four bytes under what the tool makes of this frame: the
        // first try misses it and a second one is due.
        let raw = try unchecked(encoder, frame, profile, name: "raw-stop.j2c")
        let limit = try XCTUnwrap(J2KEncoder.componentBytes(of: raw)?.max()) - 4

        var asked = 0
        let out = scratch.appendingPathComponent("stopped.j2c")
        XCTAssertThrowsError(try encoder.encode(planar: frame, profile: profile, to: out,
                                                componentLimit: limit,
                                                stopWhen: { asked += 1; return true })) { error in
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(asked, 1, "asked once, after the first try, and stopped there")

        // Answered no, the frame is encoded again and ends under, as before.
        asked = 0
        let bytes = try encoder.encode(planar: frame, profile: profile, to: out,
                                       componentLimit: limit, stopWhen: { asked += 1; return false })
        XCTAssertGreaterThanOrEqual(asked, 1, "asked before each try after the first")
        XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
        let kept = try XCTUnwrap(J2KEncoder.componentBytes(of: try Data(contentsOf: out))?.max())
        XCTAssertLessThanOrEqual(kept, limit)

        // A frame that fits at once is not asked about.
        asked = 0
        _ = try encoder.encode(planar: frame, profile: profile,
                               to: scratch.appendingPathComponent("fits.j2c"),
                               componentLimit: .max, stopWhen: { asked += 1; return true })
        XCTAssertEqual(asked, 0)
    }

    /// The case behind it: the tool's own hold on a component is the 24 fps
    /// figure at every rate, so above 24 a grey frame is tens of thousands of
    /// bytes over unless the encoder looks. The first half of each pass shows
    /// that the frame used here does go over when nobody looks — without
    /// which the second half would prove nothing.
    func testAGreyFrameKeepsItsComponentUnderTheCeilingAtEveryOtherRate() throws {
        let encoder = try requireEncoder()
        for rate in [DCIFrameRate.fps25, .fps30, .fps48, .fps60] {
            let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: rate)
            let (w, h) = profile.size
            let frame = greyFrame(width: w, height: h)
            let limit = rate.maximumComponentBytes

            let raw = try unchecked(encoder, frame, profile, name: "raw-\(rate.value).j2c")
            let rawLargest = try XCTUnwrap(J2KEncoder.componentBytes(of: raw)?.max())
            XCTAssertGreaterThan(rawLargest, limit, "\(rate.value) fps: left alone, this frame is over")

            let out = scratch.appendingPathComponent("grey-\(rate.value).j2c")
            let bytes = try encoder.encode(planar: frame, profile: profile, to: out)
            let largest = try XCTUnwrap(J2KEncoder.componentBytes(of: Data(contentsOf: out))?.max())
            XCTAssertLessThanOrEqual(largest, limit, "\(rate.value) fps")
            XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes, "\(rate.value) fps")
            XCTAssertGreaterThan(largest, limit * 97 / 100,
                                 "\(rate.value) fps: under the ceiling, not far below it")
        }
    }

    /// A frame with some colour in it: its largest component is over, and
    /// when the frame is aimed lower the two others shrink first, so the
    /// large one keeps more than its share. It still has to end under.
    func testAFrameWhoseOtherComponentsGiveWayFirstStillEndsUnder() throws {
        let encoder = try requireEncoder()
        for (rate, colour) in [(DCIFrameRate.fps25, 0.2), (.fps25, 0.25), (.fps30, 0.25)] {
            let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: rate)
            let (w, h) = profile.size
            let frame = greyFrame(width: w, height: h, colour: colour)
            let limit = rate.maximumComponentBytes

            let raw = try unchecked(encoder, frame, profile, name: "raw-mix-\(rate.value)-\(colour).j2c")
            XCTAssertGreaterThan(try XCTUnwrap(J2KEncoder.componentBytes(of: raw)?.max()), limit,
                                 "\(rate.value) fps, colour \(colour): left alone, this frame is over")

            let out = scratch.appendingPathComponent("mix-\(rate.value)-\(colour).j2c")
            let bytes = try encoder.encode(planar: frame, profile: profile, to: out)
            let components = try XCTUnwrap(J2KEncoder.componentBytes(of: Data(contentsOf: out)))
            XCTAssertLessThanOrEqual(components.max()!, limit, "\(rate.value) fps, colour \(colour)")
            XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
            XCTAssertGreaterThan(components.max()!, limit * 85 / 100,
                                 "\(rate.value) fps, colour \(colour): the frame was not thrown away to get there")
        }
    }

    /// At 4K the ceiling is set on the 2K portion of each component: the
    /// first three of the six tile-parts.
    func testFourKHoldsTheTwoKPortionOfAComponentUnderTheCeiling() throws {
        let encoder = try requireEncoder()
        for rate in [DCIFrameRate.fps25, .fps30] {
            let profile = DCIProfile(container: .k4, aspect: .flat, frameRate: rate)
            let (w, h) = profile.size
            let frame = enlargedGreyFrame(width: w, height: h)
            let limit = rate.maximumComponentBytes

            let raw = try unchecked(encoder, frame, profile, name: "raw-4k-\(rate.value).j2c")
            XCTAssertGreaterThan(try XCTUnwrap(J2KEncoder.componentBytes(of: raw)?.max()), limit,
                                 "\(rate.value) fps: left alone, this frame is over")

            let out = scratch.appendingPathComponent("4k-\(rate.value).j2c")
            let bytes = try encoder.encode(planar: frame, profile: profile, to: out)
            let data = try Data(contentsOf: out)
            XCTAssertEqual(J2KEncoder.tilePartBytes(of: data).count, 6)
            let largest = try XCTUnwrap(J2KEncoder.componentBytes(of: data)?.max())
            XCTAssertLessThanOrEqual(largest, limit, "\(rate.value) fps")
            XCTAssertLessThanOrEqual(bytes, profile.maximumFrameBytes)
            XCTAssertGreaterThan(largest, limit * 95 / 100, "\(rate.value) fps")
        }
    }

    /// A picture in colour is not touched: no component near the ceiling,
    /// and the frame still presses against its own budget.
    func testAColourFrameIsLeftAsTheToolMadeIt() throws {
        let encoder = try requireEncoder()
        let profile = DCIProfile(container: .k2, aspect: .flat, frameRate: .fps25)
        let (w, h) = profile.size
        let frame = greyFrame(width: w, height: h, colour: 0.9)
        let raw = try unchecked(encoder, frame, profile, name: "raw-colour.j2c")
        let out = scratch.appendingPathComponent("colour.j2c")
        let bytes = try encoder.encode(planar: frame, profile: profile, to: out)
        let data = try Data(contentsOf: out)
        XCTAssertLessThan(try XCTUnwrap(J2KEncoder.componentBytes(of: data)?.max()), profile.frameRate.maximumComponentBytes)
        XCTAssertGreaterThan(bytes, profile.maximumFrameBytes * 9 / 10)
        XCTAssertLessThanOrEqual(raw.count, profile.maximumFrameBytes,
                                 "the test frame must come out inside its budget at the first try")
        XCTAssertEqual(data, raw, "a frame inside both ceilings is the tool's first answer, untouched")
    }
}
