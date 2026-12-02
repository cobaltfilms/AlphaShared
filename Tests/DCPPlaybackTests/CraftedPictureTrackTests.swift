import XCTest
@testable import AlphaSubDCPPlayback

/// Crafted picture MXFs and J2K headers neither trap nor allocate without
/// bound (security review 2026-12-02, L-1). Each MXF here is a few hundred
/// bytes: overflow traps came from files under 300 bytes, and 1.5 GB of
/// frame index from 412.
final class CraftedPictureTrackTests: XCTestCase {

    private func be16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    private func be32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (24 - 8 * UInt32($0))) & 0xFF) } }
    private func be64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (56 - 8 * UInt64($0))) & 0xFF) } }
    private func ber4(_ n: Int) -> [UInt8] { [0x83, UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }
    private func klv(_ key: [UInt8], _ value: [UInt8]) -> [UInt8] { key + ber4(value.count) + value }
    private func tag(_ t: UInt16, _ v: [UInt8]) -> [UInt8] { be16(t) + be16(UInt16(v.count)) + v }

    private let partitionKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00]
    private let essenceKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x02, 0x01, 0x01, 0x0D, 0x01, 0x03, 0x01, 0x15, 0x01, 0x08, 0x01]
    private let indexKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x53, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x10, 0x01, 0x00]
    private let ripKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x11, 0x01, 0x00]
    private let otherKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x53, 0x01, 0x01, 0x0D, 0x01, 0x01, 0x01, 0x01, 0x01, 0x2F, 0x00]

    /// Header and body partitions, one picture KLV, `indexPartition`, and a
    /// RandomIndexPack naming the body and the index partition.
    private func mxf(indexPartition: [UInt8]) -> [UInt8] {
        var f: [UInt8] = klv(partitionKey, [UInt8](repeating: 0, count: 16))
        let body = f.count
        f += klv(partitionKey, [UInt8](repeating: 0, count: 16))
        f += klv(essenceKey, [0xFF, 0x4F, 0xFF, 0x51] + [UInt8](repeating: 0, count: 60))
        let index = f.count
        f += indexPartition
        let pairs = be32(0) + be64(UInt64(index)) + be32(1) + be64(UInt64(body))
        f += ripKey + ber4(pairs.count + 4) + pairs + be32(UInt32(16 + 4 + pairs.count + 4))
        return f
    }

    private func entry(_ streamOffset: UInt64) -> [UInt8] { [0, 0, 0x80] + be64(streamOffset) }

    private func reader(_ bytes: [UInt8]) throws -> MXFPictureReader {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crafted-\(UUID().uuidString).mxf")
        try Data(bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try MXFPictureReader(url: url)
    }

    /// Opens the track and reads every frame it claims, within a time limit.
    private func open(_ bytes: [UInt8], file: StaticString = #filePath, line: UInt = #line) throws -> MXFPictureReader {
        let r = try reader(bytes)
        let started = Date()
        if let frames = try? r.frameCount() {
            XCTAssertLessThanOrEqual(frames, bytes.count / 17, "no more frames than the file can hold", file: file, line: line)
            for i in 0..<frames { _ = try? r.codestream(at: i) }
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, file: file, line: line)
        return r
    }

    func testAWellFormedTableIsStillUsed() throws {
        let r = try open(mxf(indexPartition: klv(indexKey, tag(0x3F0A, be32(2) + be32(11) + entry(0) + entry(40)))))
        XCTAssertEqual(r.indexSource, .indexTable)
        XCTAssertEqual(try r.frameCount(), 2)
    }

    /// essenceStart + StreamOffset with StreamOffset = 2^64 − 1.
    func testStreamOffsetPastTheFile() throws {
        let r = try open(mxf(indexPartition: klv(indexKey, tag(0x3F0A, be32(2) + be32(11) + entry(0) + entry(.max)))))
        XCTAssertEqual(r.indexSource, .klvWalk)
    }

    /// valueStart + valueLength with an eight-byte BER length of Int.max.
    func testBERLengthOfIntMax() throws {
        _ = try open(mxf(indexPartition: otherKey + [0x88] + be64(UInt64(Int.max)) + [UInt8](repeating: 0, count: 8)))
        XCTAssertNil(MXFPictureReader.parseKLVHeader(Data(otherKey + [0x88] + be64(UInt64(Int.max)))))
    }

    /// 4 + 4 + count × size, with count × size exactly Int.max.
    func testEntryArrayWhoseSizeIsIntMax() throws {
        _ = try open(mxf(indexPartition: klv(indexKey, tag(0x3F0A, be32(2_323_823_089) + be32(3_969_050_863)))))
    }

    /// Constant-size segments, each claiming ten million frames of one byte.
    func testConstantSizeSegmentsCannotOutgrowTheFile() throws {
        var partition: [UInt8] = []
        for i in 0..<8 {
            partition += klv(indexKey, tag(0x3F0C, be64(UInt64(i))) + tag(0x3F05, be32(1)) + tag(0x3F0D, be64(10_000_000)))
        }
        let r = try open(mxf(indexPartition: partition))
        XCTAssertEqual(r.indexSource, .klvWalk)
        XCTAssertEqual(try r.frameCount(), 1)
    }

    /// The KLV walk accepts any BER length under 2^56; a frame claiming one
    /// is refused before the read rather than allocated.
    func testAFrameClaimingTerabytesIsNotRead() throws {
        let head = klv(partitionKey, [UInt8](repeating: 0, count: 16))
        let frame = essenceKey + [0x88] + be64(1 << 40) + [0xFF, 0x4F, 0xFF, 0x51] + [UInt8](repeating: 0, count: 16)
        let r = try reader(head + frame)
        XCTAssertEqual(try r.frameCount(), 1)
        XCTAssertThrowsError(try r.codestream(at: 0))
    }

    /// A RandomIndexPack of 80 000 entries all naming the same BodySID-0
    /// partition, whose index is unusable: each entry was a fresh read of up
    /// to 64 MB.
    func testRepeatedIndexCandidatesAreReadOnce() throws {
        var f: [UInt8] = klv(partitionKey, [UInt8](repeating: 0, count: 16))
        let body = f.count
        f += klv(partitionKey, [UInt8](repeating: 0, count: 16))
        f += klv(essenceKey, [0xFF, 0x4F, 0xFF, 0x51] + [UInt8](repeating: 0, count: 60))
        let index = f.count
        f += klv(partitionKey, [UInt8](repeating: 0, count: 16)) + klv(otherKey, [UInt8](repeating: 0, count: 512 << 10))
        var pairs = be32(1) + be64(UInt64(body))
        for _ in 0..<80_000 { pairs += be32(0) + be64(UInt64(index)) }
        f += ripKey + ber4(pairs.count + 4) + pairs + be32(UInt32(16 + 4 + pairs.count + 4))
        let r = try reader(f)
        let started = Date()
        XCTAssertEqual(try r.frameCount(), 1)
        XCTAssertEqual(r.indexSource, .klvWalk)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    // MARK: J2K

    /// SOC + SIZ with the given grid, offset and component count.
    private func siz(width: UInt32, height: UInt32, xOffset: UInt32 = 0, yOffset: UInt32 = 0,
                     components: UInt16 = 3) -> Data {
        var b: [UInt8] = [0xFF, 0x4F, 0xFF, 0x51] + be16(38 + 3 * components) + be16(3)
        b += be32(width) + be32(height) + be32(xOffset) + be32(yOffset)
        b += be32(width) + be32(height) + be32(0) + be32(0) + be16(components)
        for _ in 0..<components { b += [0x0B, 0x01, 0x01] }
        return Data(b + [UInt8](repeating: 0, count: 16))
    }

    func testImpossibleGeometryIsRefused() throws {
        XCTAssertEqual(try J2KCodestreamInfo(codestream: siz(width: 2048, height: 1080)).planarByteCount,
                       2048 * 1080 * 3 * 2)
        // An offset past the grid made the size negative.
        XCTAssertThrowsError(try J2KCodestreamInfo(codestream: siz(width: 10, height: 10, xOffset: 20)))
        // Four 32-bit values multiplied in planarByteCount.
        XCTAssertThrowsError(try J2KCodestreamInfo(codestream: siz(width: .max, height: .max, components: 16_384)))
        XCTAssertThrowsError(try J2KCodestreamInfo(codestream: siz(width: 70_000, height: 10)))
    }

    /// A few hundred bytes of codestream can describe a huge blank picture;
    /// the decode is refused before it runs.
    func testAFrameTooLargeToHoldIsNotDecoded() {
        let decoder = GrokDecoder(binaryOverride: "/nonexistent/grk_decompress")
        XCTAssertThrowsError(try decoder.decodeToPlanar(siz(width: 16_384, height: 16_384, components: 16)))
        // The image path takes the same caps.
        XCTAssertThrowsError(try decoder.decodeToCGImage(siz(width: 16_384, height: 16_384, components: 16)))
        XCTAssertThrowsError(try decoder.decodeToCGImage(siz(width: 10, height: 10, xOffset: 20)))
    }

    /// The decoder's stdout is kept only up to the frame's size: a decoder
    /// (here a stand-in) that writes far more is stopped, and the frame fails.
    func testDecoderOutputPastTheFrameIsNotKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-grok-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("grk_decompress")
        try "#!/bin/sh\nexec /bin/dd if=/dev/zero bs=1048576 count=256 2>/dev/null\n"
            .write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let started = Date()
        XCTAssertThrowsError(try GrokDecoder(binaryOverride: tool.path).decodeToPlanar(siz(width: 16, height: 16)))
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    }
}
