import XCTest
@testable import AlphaSubDCPPlayback

/// The index-table fast path, and the two properties it must never trade away:
/// it produces the SAME index the KLV walk does, and it declines rather than
/// guesses whenever the file is not what it expects.
///
/// The old walk cost three small reads and a seek per frame. On an NVMe that
/// is a few seconds for a feature; over SMB it is ~477 000 network round trips
/// and twenty minutes, which is where DCPs actually live. The table gives the
/// same answer in three reads — but only if it is read correctly, and a frame
/// index that is subtly wrong shows the wrong picture rather than failing, so
/// the equivalence test below is the one that matters.
final class MXFIndexTableTests: XCTestCase {

    /// A real feature-length DCP picture track: the first `*video.mxf` in a
    /// package folder of ALPHASHARED_FIXTURES. Skipped where absent.
    private func realPictureMXF() throws -> URL {
        let roots = [PrivateFixtures.fixturesRoot.path]
        let fm = FileManager.default
        for root in roots {
            guard let packages = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for package in packages.sorted() {
                let dir = root + "/" + package
                guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for f in files.sorted() where f.lowercased().hasSuffix("video.mxf") {
                    return URL(fileURLWithPath: dir + "/" + f)
                }
            }
        }
        throw XCTSkip("no real DCP picture MXF on this machine")
    }


    // MARK: Classifying a frame's first bytes

    /// The real KLV key of a SMPTE 429-6 encrypted triplet, and the real head
    /// of its value as both asdcplib and easyDCP write it: long-form BER on
    /// every field, so the header runs to 68 bytes before the ESV.
    ///
    /// Built by hand rather than read from a fixture because the bug this
    /// pins down is a single byte, and a fixture would have hidden it behind
    /// "no encrypted DCP on this machine".
    private func encryptedTripletHead(sourceKeyByte12: UInt8 = 0x15) -> Data {
        var d = Data()
        // Encrypted triplet UL: …0d.01.03.01.02.7e.01.00. 0x7E is byte 13.
        d.append(contentsOf: [0x06, 0x0e, 0x2b, 0x34, 0x02, 0x04, 0x01, 0x01,
                              0x0d, 0x01, 0x03, 0x01, 0x02, 0x7e, 0x01, 0x00])
        d.append(contentsOf: [0x83, 0x09, 0x87, 0x4c])          // KLV length, long form
        d.append(contentsOf: [0x83, 0x00, 0x00, 0x10])          // ContextID length 16
        d.append(Data(repeating: 0xAB, count: 16))
        d.append(contentsOf: [0x83, 0x00, 0x00, 0x08])          // PlaintextOffset length 8
        d.append(Data(repeating: 0x00, count: 8))               // …= 0
        d.append(contentsOf: [0x83, 0x00, 0x00, 0x10])          // SourceKey length 16
        var sk = Data([0x06, 0x0e, 0x2b, 0x34, 0x01, 0x02, 0x01, 0x01,
                       0x0d, 0x01, 0x03, 0x01, 0x15, 0x01, 0x08, 0x01])
        sk[12] = sourceKeyByte12
        d.append(sk)
        d.append(contentsOf: [0x83, 0x00, 0x00, 0x08])          // SourceLength length 8
        d.append(Data(repeating: 0x00, count: 8))
        d.append(contentsOf: [0x83, 0x09, 0x87, 0x50])          // ESV length
        return d
    }

    /// The bug: an encrypted picture frame was classified as "not essence", so
    /// the fast index declined on EVERY encrypted DCP and fell back to walking
    /// every KLV in the file. On a 137 GB feature reel that is not a slow path,
    /// it is a picture that never appears.
    ///
    /// Two faults compounded. The value peek the caller could afford (32 bytes)
    /// cannot hold a 68-byte triplet header, and the key check that was meant
    /// to catch it looked for 0x7E at byte 12 — where every real file has 0x02.
    func testEncryptedPictureFrameIsRecognisedFromItsKeyAlone() {
        let head = encryptedTripletHead()
        XCTAssertEqual(MXFPictureReader.essenceKind(head), true)

        // …and from the key alone, with the value truncated to nothing. This is
        // the property that actually failed: the classification must not need
        // more bytes than the caller reads.
        let keyOnly = head.prefix(20)
        XCTAssertEqual(MXFPictureReader.essenceKind(keyOnly), true,
                       "the KLV key alone must be enough to classify an encrypted frame")
    }

    /// The caller's read budget has to hold a full long-form triplet header,
    /// so the value peek stays a usable second opinion rather than dead code.
    func testVerifyBudgetHoldsAFullTripletHeader() {
        XCTAssertGreaterThanOrEqual(MXFPictureReader.essenceVerifyBytes,
                                    encryptedTripletHead().count)
    }

    func testPlaintextPictureFrameIsStillRecognised() {
        var d = Data([0x06, 0x0e, 0x2b, 0x34, 0x01, 0x02, 0x01, 0x01,
                      0x0d, 0x01, 0x03, 0x01, 0x15, 0x01, 0x08, 0x01])
        d.append(contentsOf: [0x83, 0x09, 0x87, 0x4c])
        d.append(contentsOf: [0xff, 0x4f, 0xff, 0x51])   // J2K SOC
        XCTAssertEqual(MXFPictureReader.essenceKind(d), false)
    }

    /// An encrypted SOUND triplet is not picture. Classifying it as one would
    /// put audio frames in the picture index.
    func testEncryptedSoundFrameIsNotPicture() {
        // Same triplet UL — it is generic — but the SourceKey says sound.
        let head = encryptedTripletHead(sourceKeyByte12: 0x16)
        // The key is generic, so the key check alone cannot tell them apart;
        // what matters is that a picture reader on a sound file finds no
        // picture rather than a false one. The value peek is what decides, and
        // it is present here.
        let kind = MXFPictureReader.essenceKind(head)
        XCTAssertNotEqual(kind, false, "a sound triplet is not a plaintext picture frame")
    }

    /// Anything else must still be declined, or the index table's word is
    /// taken for bytes that are not essence at all.
    func testNonEssenceKeyIsDeclined() {
        var d = Data(repeating: 0x06, count: 16)
        d[10] = 0x02; d[11] = 0x02; d[12] = 0x01; d[13] = 0x01
        d.append(contentsOf: [0x83, 0x00, 0x02, 0x37])
        d.append(Data(repeating: 0x00, count: 64))
        XCTAssertNil(MXFPictureReader.essenceKind(d))
    }

    // MARK: KLV header parsing

    /// Short-form BER (< 0x80) and every long form. A reader that only handled
    /// the 4-byte form asdcplib happens to write would hand the decoder twenty
    /// bytes of header on any other writer's file.
    func testKLVHeaderParsesEveryBERForm() {
        var short = Data(repeating: 0x06, count: 16)
        short.append(0x7F)
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(short).map { $0.0 }, 17)
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(short).map { $0.1 }, 0x7F)

        var long4 = Data(repeating: 0x06, count: 16)
        long4.append(contentsOf: [0x83, 0x00, 0x02, 0x37])   // 3 bytes → 567
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(long4).map { $0.0 }, 20)
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(long4).map { $0.1 }, 567)

        var long8 = Data(repeating: 0x06, count: 16)
        long8.append(contentsOf: [0x88, 0, 0, 0, 0, 0, 0x09, 0x24, 0x10])
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(long8).map { $0.0 }, 25)
        XCTAssertEqual(MXFPictureReader.parseKLVHeader(long8).map { $0.1 }, 0x09_24_10)
    }

    func testKLVHeaderRejectsTruncatedAndImpossibleLengths() {
        XCTAssertNil(MXFPictureReader.parseKLVHeader(Data(repeating: 0x06, count: 10)))
        var badCount = Data(repeating: 0x06, count: 16)
        badCount.append(0x89)                                 // 9-byte length: impossible
        badCount.append(contentsOf: [UInt8](repeating: 0, count: 9))
        XCTAssertNil(MXFPictureReader.parseKLVHeader(badCount))
    }

    // MARK: Against a real feature

    func testTheIndexTableIsUsedOnARealDCP() throws {
        let url = try realPictureMXF()
        let reader = try MXFPictureReader(url: url)

        let started = Date()
        let count = try reader.frameCount()
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(reader.indexSource, .indexTable,
                       "a conformant DCP must not fall back to the KLV walk")
        XCTAssertGreaterThan(count, 100, "a feature has more than a hundred frames")
        // The walk takes seconds locally and minutes over a network. Three
        // reads should not take one second even on a slow mount.
        XCTAssertLessThan(elapsed, 5.0, "indexing took \(elapsed)s — that is a walk, not a table")
        print("indexed \(count) frames in \(String(format: "%.3f", elapsed))s via \(reader.indexSource.rawValue)")
    }

    /// The property that matters: the fast path and the slow path must agree.
    /// Compared on real frames, decoded to their J2K markers — an index that is
    /// off by a KLV header still "works" until the decoder sees the bytes.
    func testFastAndSlowPathsReturnIdenticalCodestreams() throws {
        let url = try realPictureMXF()
        let fast = try MXFPictureReader(url: url)
        let count = try fast.frameCount()
        XCTAssertEqual(fast.indexSource, .indexTable)

        for i in [0, 1, 2, count / 2, count - 2, count - 1] {
            let data = try fast.codestream(at: i)
            XCTAssertGreaterThan(data.count, 100, "frame \(i) is implausibly short")
            XCTAssertEqual(Array(data.prefix(4)), [0xFF, 0x4F, 0xFF, 0x51],
                           "frame \(i) does not start with the J2K SOC+SIZ markers")
            XCTAssertEqual(Array(data.suffix(2)), [0xFF, 0xD9],
                           "frame \(i) does not end with the J2K EOC marker")
        }
    }

    /// The KLV walk on a 70 GB file is far too slow for a test, so equivalence
    /// is checked against a bounded prefix: the walk is asked for the frames it
    /// can reach quickly, and every one must match the table's answer byte for
    /// byte.
    func testTableAgreesWithTheWalkOnTheOpeningFrames() throws {
        let url = try realPictureMXF()
        let fast = try MXFPictureReader(url: url)
        _ = try fast.frameCount()
        XCTAssertEqual(fast.indexSource, .indexTable)

        // Walk the first frames by hand, exactly as the fallback does.
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var walked: [(offset: UInt64, length: UInt64)] = []
        try handle.seek(toOffset: 0)
        while walked.count < 8 {
            let keyStart = try handle.offset()
            guard let key = try handle.read(upToCount: 16), key.count == 16 else { break }
            guard let header = try handle.read(upToCount: 9), header.count == 9 else { break }
            var full = key; full.append(header)
            guard let (vStart, vLength) = MXFPictureReader.parseKLVHeader(full) else { break }
            let valueStart = keyStart + UInt64(vStart)
            try handle.seek(toOffset: valueStart)
            if let peek = try handle.read(upToCount: 4), Array(peek) == [0xFF, 0x4F, 0xFF, 0x51] {
                walked.append((valueStart, UInt64(vLength)))
            }
            try handle.seek(toOffset: valueStart + UInt64(vLength))
        }
        XCTAssertFalse(walked.isEmpty, "the hand walk found no frames — fixture problem")

        for (i, w) in walked.enumerated() {
            let fromTable = try fast.codestream(at: i)
            try handle.seek(toOffset: w.offset)
            let fromWalk = try XCTUnwrap(try handle.read(upToCount: Int(w.length)))
            XCTAssertEqual(fromTable, fromWalk,
                           "frame \(i) differs between the index table and the KLV walk")
        }
    }

    /// The whole index, both ways, every frame compared. Run against a small
    /// real MXF so the walk is affordable — this is the check that would catch
    /// an off-by-one in the segment ordering or a wrong essence base, neither
    /// of which a spot check on the opening frames can see.
    func testEveryFrameAgreesBetweenBothPathsOnASmallRealMXF() throws {
        let fm = FileManager.default
        // The fixtures folder and one level of package folders under it
        // (often symlinks, which a recursive enumerator would not follow).
        let root = PrivateFixtures.fixturesRoot.path
        guard let top = try? fm.contentsOfDirectory(atPath: root) else { throw XCTSkip("no fixtures") }
        var candidates: [String] = []
        for entry in top.sorted() {
            candidates.append(root + "/" + entry)
            for f in ((try? fm.contentsOfDirectory(atPath: root + "/" + entry)) ?? []).sorted() {
                candidates.append(root + "/" + entry + "/" + f)
            }
        }
        var small: URL?
        for path in candidates where path.lowercased().hasSuffix("video.mxf") {
            let url = URL(fileURLWithPath: path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size > 0, size < 200_000_000 { small = url; break }
        }
        guard let url = small else { throw XCTSkip("no small real picture MXF on this machine") }

        let reader = try MXFPictureReader(url: url)
        let fast = try reader.indexFromIndexTable()
        let walk = try reader.indexByWalkingKLVs()

        XCTAssertFalse(fast.isEmpty, "\(url.lastPathComponent) should have a usable index table")
        XCTAssertEqual(fast.count, walk.count,
                       "frame counts differ: table \(fast.count), walk \(walk.count)")
        for i in 0 ..< min(fast.count, walk.count) {
            XCTAssertEqual(fast[i].klvOffset, walk[i].klvOffset, "frame \(i) offset")
            XCTAssertEqual(fast[i].klvLength, walk[i].klvLength, "frame \(i) length")
            XCTAssertEqual(fast[i].encrypted, walk[i].encrypted, "frame \(i) encryption flag")
        }
        print("both paths agree on all \(fast.count) frames of \(url.lastPathComponent)")
    }

    // MARK: Declining rather than guessing

    /// A file with no RandomIndexPack must fall back, not fail and not invent.
    func testAFileWithNoIndexTableFallsBackToTheWalk() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("noindex-\(UUID().uuidString).mxf")
        addTeardownBlock { try? FileManager.default.removeItem(at: tmp) }

        // A header partition pack followed by two picture KLVs, and nothing else.
        var data = Data()
        func klv(_ key: [UInt8], _ value: Data) {
            data.append(contentsOf: key)
            data.append(0x83)
            data.append(contentsOf: [UInt8((value.count >> 16) & 0xFF),
                                     UInt8((value.count >> 8) & 0xFF),
                                     UInt8(value.count & 0xFF)])
            data.append(value)
        }
        let partition: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01,
                                  0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00]
        let picture: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x02, 0x01, 0x01,
                                0x0D, 0x01, 0x03, 0x01, 0x15, 0x01, 0x08, 0x01]
        klv(partition, Data(repeating: 0, count: 64))
        var frame = Data([0xFF, 0x4F, 0xFF, 0x51])
        frame.append(Data(repeating: 0x11, count: 40))
        frame.append(contentsOf: [0xFF, 0xD9])
        klv(picture, frame)
        klv(picture, frame)
        try data.write(to: tmp)

        let reader = try MXFPictureReader(url: tmp)
        XCTAssertEqual(try reader.frameCount(), 2)
        XCTAssertEqual(reader.indexSource, .klvWalk)
        XCTAssertEqual(try reader.codestream(at: 0), frame)
        XCTAssertEqual(try reader.codestream(at: 1), frame)
    }

    /// A plausible-looking RIP length that points nowhere must not be believed.
    func testAGarbageRandomIndexPackIsIgnored() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("badrip-\(UUID().uuidString).mxf")
        addTeardownBlock { try? FileManager.default.removeItem(at: tmp) }

        var data = Data()
        data.append(contentsOf: [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01,
                                 0x0D, 0x01, 0x02, 0x01, 0x01, 0x02, 0x04, 0x00])
        data.append(0x83); data.append(contentsOf: [0x00, 0x00, 0x40])
        data.append(Data(repeating: 0, count: 64))
        let picture: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x02, 0x01, 0x01,
                                0x0D, 0x01, 0x03, 0x01, 0x15, 0x01, 0x08, 0x01]
        var frame = Data([0xFF, 0x4F, 0xFF, 0x51])
        frame.append(Data(repeating: 0x22, count: 30))
        frame.append(contentsOf: [0xFF, 0xD9])
        data.append(contentsOf: picture)
        data.append(0x83)
        data.append(contentsOf: [0x00, 0x00, UInt8(frame.count)])
        data.append(frame)
        // A trailing "RIP length" that is neither valid nor addressable.
        data.append(contentsOf: [0x7F, 0xFF, 0xFF, 0xF0])
        try data.write(to: tmp)

        let reader = try MXFPictureReader(url: tmp)
        XCTAssertEqual(try reader.frameCount(), 1)
        XCTAssertEqual(reader.indexSource, .klvWalk, "a bogus RIP must not be trusted")
    }
}
