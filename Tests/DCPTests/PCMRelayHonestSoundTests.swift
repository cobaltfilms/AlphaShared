import XCTest
import ASDCPBridge

/// The other half of the M5 bounds (review, 2026-12-01): the checks that
/// refuse a crafted sound file must not refuse an honest one. Every DCP edit
/// rate, 1 to 16 channels, 48 and 96 kHz, 16 and 24 bits still widens to 16
/// channels and reads back frame by frame.
///
/// The bridge only writes 48 kHz / 24-bit, so the 96 kHz and 16-bit files are
/// made by relabelling a file whose frames are the same number of bytes:
/// 2000 samples × 3 bytes × 32 channels is also 4000 × 3 × 16.
final class PCMRelayHonestSoundTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pcm-honest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func writeSilence(channels: Int32, rate: (Int32, Int32)) throws -> URL {
        let url = dir.appendingPathComponent("src-\(UUID().uuidString).mxf")
        var err = [CChar](repeating: 0, count: 512)
        var mca = [CChar](repeating: 0, count: 65536)
        let status = asdcpb_write_pcm_silence(url.path, "11111111-2222-3333-4444-555555555555",
                                              channels, rate.0, rate.1, 3, 0, nil, nil, 0,
                                              &mca, Int32(mca.count), &err, 512)
        XCTAssertEqual(status, 0, "\(channels) ch @ \(rate): " + String(cString: err))
        return url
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

    private func be(_ value: UInt32, _ bytes: Int) -> [UInt8] {
        (0..<bytes).reversed().map { UInt8((value >> (8 * UInt32($0))) & 0xFF) }
    }

    /// Relabels the wave descriptor: channel count (3D07), sample width
    /// (3D01), sampling rate (3D03), block align (3D0A), bytes per second (3D09).
    private func relabel(_ url: URL, from: (channels: UInt32, bits: UInt32, rate: UInt32),
                         to: (channels: UInt32, bits: UInt32, rate: UInt32)) throws {
        func align(_ d: (channels: UInt32, bits: UInt32, rate: UInt32)) -> UInt32 { d.channels * d.bits / 8 }
        XCTAssertGreaterThan(try patch(url, [0x3D, 0x07, 0x00, 0x04] + be(from.channels, 4),
                                            [0x3D, 0x07, 0x00, 0x04] + be(to.channels, 4)), 0, "channel count")
        if from.bits != to.bits {
            XCTAssertGreaterThan(try patch(url, [0x3D, 0x01, 0x00, 0x04] + be(from.bits, 4),
                                                [0x3D, 0x01, 0x00, 0x04] + be(to.bits, 4)), 0, "sample width")
        }
        if from.rate != to.rate {
            XCTAssertGreaterThan(try patch(url, [0x3D, 0x03, 0x00, 0x08] + be(from.rate, 4) + be(1, 4),
                                                [0x3D, 0x03, 0x00, 0x08] + be(to.rate, 4) + be(1, 4)), 0, "sampling rate")
        }
        XCTAssertGreaterThan(try patch(url, [0x3D, 0x0A, 0x00, 0x02] + be(align(from), 2),
                                            [0x3D, 0x0A, 0x00, 0x02] + be(align(to), 2)), 0, "block align")
        _ = try patch(url, [0x3D, 0x09, 0x00, 0x04] + be(align(from) * from.rate, 4),
                           [0x3D, 0x09, 0x00, 0x04] + be(align(to) * to.rate, 4))
    }

    private func probe(_ url: URL) -> (channels: Int32, bits: Int32, rate: Int32)? {
        var channels: Int32 = 0, bits: Int32 = 0, rate: Int32 = 0
        var samples: Int64 = 0
        var err = [CChar](repeating: 0, count: 512)
        guard asdcpb_probe_pcm(url.path, &channels, &bits, &rate, &samples, &err, 512) == 0 else { return nil }
        return (channels, bits, rate)
    }

    /// Widens `source` to 16 channels, then reads the first and last frame of
    /// both files; returns the size of the widened file's first frame, or nil
    /// with the failure recorded.
    private func widenAndRead(_ source: URL, _ label: String) -> Int? {
        var err = [CChar](repeating: 0, count: 512)
        var mca = [CChar](repeating: 0, count: 65536)
        let out = dir.appendingPathComponent("out-\(UUID().uuidString).mxf")
        let status = asdcpb_relay_pcm_channels(source.path, out.path, "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                                               16, 0, nil, nil, nil, &mca, Int32(mca.count),
                                               nil, nil, &err, 512)
        guard status == 0 else {
            XCTFail("\(label): widening refused — " + String(cString: err))
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var first: Int32 = 0, last: Int32 = 0
        for file in [source, out] {
            guard asdcpb_read_pcm_frame(file.path, 0, &buffer, Int32(buffer.count), &first, &err, 512) == 0,
                  asdcpb_read_pcm_frame(file.path, 2, &buffer, Int32(buffer.count), &last, &err, 512) == 0
            else {
                XCTFail("\(label): reading \(file == source ? "the source" : "the widened file") refused — "
                        + String(cString: err))
                return nil
            }
        }
        XCTAssertEqual(probe(out)?.channels, 16, label)
        return Int(first)
    }

    func testEveryDCPEditRateAndChannelCountStillWidensAndReads() throws {
        // Every rate asdcplib writes sound at (it has no 29.97 for a DCP).
        let rates: [(Int32, Int32)] = [(24, 1), (25, 1), (30, 1), (48, 1), (50, 1), (60, 1),
                                       (96, 1), (100, 1), (120, 1), (24000, 1001)]
        for rate in rates {
            for channels: Int32 in [1, 2, 6, 8, 12, 16] {
                let label = "\(channels) ch @ \(rate.0)/\(rate.1)"
                let source = try writeSilence(channels: channels, rate: rate)
                guard let bytes = widenAndRead(source, label) else { continue }
                XCTAssertEqual(bytes % (3 * 16), 0, label)
                if rate.1 == 1 { XCTAssertEqual(bytes, Int(48000 / rate.0) * 3 * 16, label) }
            }
        }
    }

    func testNinetySixKilohertzAndSixteenBitSoundStillWidensAndReads() throws {
        // Written as 48 kHz / 24-bit with `written` channels at 24 fps, whose
        // frames are exactly as long as those of the layout it is relabelled
        // as; `widened` is one frame of the 16-channel result.
        let cases: [(written: UInt32, to: (channels: UInt32, bits: UInt32, rate: UInt32), widened: Int)] = [
            (32, (16, 24, 96000), 4000 * 3 * 16),   // 96 kHz, 24-bit, 16 channels
            (12, (6, 24, 96000), 4000 * 3 * 16),    // 96 kHz, 24-bit, 5.1
            (2, (3, 16, 48000), 2000 * 2 * 16),     // 48 kHz, 16-bit
            (10, (15, 16, 48000), 2000 * 2 * 16),   // 48 kHz, 16-bit, 15 channels
            (12, (9, 16, 96000), 4000 * 2 * 16),    // 96 kHz, 16-bit
        ]
        for item in cases {
            let label = "\(item.to.rate) Hz, \(item.to.bits)-bit, \(item.to.channels) ch"
            let source = try writeSilence(channels: Int32(item.written), rate: (24, 1))
            try relabel(source, from: (item.written, 24, 48000), to: item.to)
            let seen = try XCTUnwrap(probe(source), label)
            XCTAssertEqual(seen.channels, Int32(item.to.channels), label)
            XCTAssertEqual(seen.bits, Int32(item.to.bits), label)
            XCTAssertEqual(seen.rate, Int32(item.to.rate), label)
            XCTAssertEqual(widenAndRead(source, label), item.widened, label)
        }
    }
}
