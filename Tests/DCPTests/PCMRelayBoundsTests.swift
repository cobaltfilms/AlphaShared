import XCTest
import ASDCPBridge

/// Widening a crafted sound MXF to 16 channels is refused instead of
/// overflowing the heap (security review 2026-12-01, M5). Both inputs are the
/// review's proofs of concept, rebuilt here: under AddressSanitizer the old
/// code wrote 96 bytes past a 96000-byte buffer (first case) and 134218 bytes
/// past an 8704-byte one (second case).
final class PCMRelayBoundsTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-relay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func writeSilence(_ url: URL, channels: Int32, rate: (Int32, Int32)) throws {
        var err = [CChar](repeating: 0, count: 512)
        var mca = [CChar](repeating: 0, count: 65536)
        let status = asdcpb_write_pcm_silence(url.path, "11111111-2222-3333-4444-555555555555",
                                              channels, rate.0, rate.1, 3, 0, nil, nil, 0,
                                              &mca, Int32(mca.count), &err, 512)
        XCTAssertEqual(status, 0, String(cString: err))
    }

    /// Replaces every occurrence of `from` with `to`; returns the count.
    private func patch(_ url: URL, _ from: [UInt8], _ to: [UInt8]) throws -> Int {
        var bytes = [UInt8](try Data(contentsOf: url))
        var count = 0
        var i = 0
        while i + from.count <= bytes.count {
            if Array(bytes[i..<(i + from.count)]) == from {
                bytes.replaceSubrange(i..<(i + from.count), with: to)
                count += 1
                i += from.count
            } else {
                i += 1
            }
        }
        try Data(bytes).write(to: url)
        return count
    }

    private func relay(_ input: URL, to channels: Int32) -> (status: Int32, error: String) {
        var err = [CChar](repeating: 0, count: 512)
        var mca = [CChar](repeating: 0, count: 65536)
        let out = dir.appendingPathComponent("out-\(UUID().uuidString).mxf")
        let status = asdcpb_relay_pcm_channels(input.path, out.path,
                                               "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                                               channels, 0, nil, nil, nil, &mca, Int32(mca.count),
                                               nil, nil, &err, 512)
        return (status, String(cString: err))
    }

    func testAnEditRateThatUnderstatesTheFrameSizeIsRefused() throws {
        // 23.976 frames are 2002 samples (6006 bytes mono); declaring 24/1
        // promises 2000 (6000 bytes).
        let mxf = dir.appendingPathComponent("lying-rate.mxf")
        try writeSilence(mxf, channels: 1, rate: (24000, 1001))
        XCTAssertGreaterThan(try patch(mxf, [0x00, 0x00, 0x5D, 0xC0, 0x00, 0x00, 0x03, 0xE9],
                                            [0x00, 0x00, 0x00, 0x18, 0x00, 0x00, 0x00, 0x01]), 0)
        let result = relay(mxf, to: 16)
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.error.contains("does not allow"), result.error)
    }

    func testAHugeSampleWidthIsRefused() throws {
        let mxf = dir.appendingPathComponent("wide-samples.mxf")
        try writeSilence(mxf, channels: 64, rate: (24, 1))
        // ChannelCount (local tag 3D07) 64 → 1, QuantizationBits (3D01) 24 → 1073744.
        XCTAssertGreaterThan(try patch(mxf, [0x3D, 0x07, 0x00, 0x04, 0x00, 0x00, 0x00, 0x40],
                                            [0x3D, 0x07, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01]), 0)
        XCTAssertGreaterThan(try patch(mxf, [0x3D, 0x01, 0x00, 0x04, 0x00, 0x00, 0x00, 0x18],
                                            [0x3D, 0x01, 0x00, 0x04, 0x00, 0x10, 0x62, 0x50]), 0)
        let result = relay(mxf, to: 16)
        XCTAssertEqual(result.status, 1)
        XCTAssertTrue(result.error.contains("sample width"), result.error)

        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var bytes: Int32 = 0
        var err = [CChar](repeating: 0, count: 512)
        XCTAssertEqual(asdcpb_read_pcm_frame(mxf.path, 0, &buffer, Int32(buffer.count), &bytes, &err, 512), 1)
    }

    /// L9: the routed writer's error paths formatted their message from a
    /// source it had just freed (heap-use-after-free under ASan). The message
    /// must still name the file.
    func testRoutedWriterNamesAShortSourceAfterFreeingIt() throws {
        let wav = dir.appendingPathComponent("short.wav")
        var data = Data("RIFF".utf8)
        func le(_ v: UInt32, _ n: Int) { for i in 0..<n { data.append(UInt8((v >> (8 * UInt32(i))) & 255)) } }
        let bytes: UInt32 = 4800 * 3                       // 0.1 s, mono, 24-bit
        le(36 + bytes, 4); data += Data("WAVEfmt ".utf8); le(16, 4)
        le(1, 2); le(1, 2); le(48000, 4); le(48000 * 3, 4); le(3, 2); le(24, 2)
        data += Data("data".utf8); le(bytes, 4); data += Data(count: Int(bytes))
        try data.write(to: wav)

        var err = [CChar](repeating: 0, count: 512)
        var mca = [CChar](repeating: 0, count: 4096)
        let status = wav.path.withCString { path -> Int32 in
            var channel = ASDCPBRoutedChannel(wavPath: path, channelInFile: 1)
            return asdcpb_write_pcm_routed(dir.appendingPathComponent("routed.mxf").path,
                                           "11111111-2222-3333-4444-555555555555", &channel, 1,
                                           24, 1, 48, 0, 0, nil, nil, 0, &mca, Int32(mca.count),
                                           nil, nil, &err, 512)
        }
        XCTAssertEqual(status, 1)
        XCTAssertTrue(String(cString: err).hasPrefix(wav.path), String(cString: err))
    }

    func testAnHonestFileStillWidens() throws {
        let mxf = dir.appendingPathComponent("honest.mxf")
        try writeSilence(mxf, channels: 6, rate: (24, 1))
        let result = relay(mxf, to: 16)
        XCTAssertEqual(result.status, 0, result.error)
    }
}
