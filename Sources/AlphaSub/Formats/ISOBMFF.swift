import Foundation

// MARK: - Minimal ISO base media file reader/writer
//
// Just enough of ISO 14496-12 / QuickTime to rewrite the samples of one video
// track without touching the others: a box tree for moov and the containers
// below it, and the sample-table arithmetic (stts, ctts, stsz, stsc, stco/co64).
// Fragmented files are not supported.

enum MP4Error: LocalizedError {
    case notMP4
    case fragmented
    case noAVCTrack
    case malformed(String)

    var errorDescription: String? {
        switch self {
        case .notMP4: return String(localized: "This is not an MP4 or MOV file.")
        case .fragmented: return String(localized: "Fragmented MP4 files are not supported.")
        case .noAVCTrack: return String(localized: "The file has no H.264 video track.")
        case .malformed(let what): return String(localized: "The file is damaged (\(what)).")
        }
    }
}

struct MP4Box {
    var type: String
    var payload: [UInt8] = []
    var children: [MP4Box] = []
    var isContainer = false

    static let containers: Set<String> = ["moov", "trak", "mdia", "minf", "stbl"]

    func child(_ t: String) -> MP4Box? { children.first { $0.type == t } }

    func serialized() -> [UInt8] {
        var body = payload
        if isContainer { body = children.flatMap { $0.serialized() } }
        let out = MP4Bytes.be32(UInt32(8 + body.count)) + MP4Bytes.fourCC(type)
        return out + body
    }

    /// The deepest container nesting accepted. A real file nests five
    /// (moov/trak/mdia/minf/stbl); a crafted one nested `trak` thousands deep
    /// and exhausted the stack, copying the remaining bytes at every level
    /// (security review 2026-12-02, L-1).
    static let maxDepth = 16

    /// Parses sibling boxes in `bytes`, descending into known containers.
    static func parse(_ bytes: [UInt8], depth: Int = 0) throws -> [MP4Box] {
        guard depth < maxDepth else { throw MP4Error.malformed("boxes nested too deeply") }
        var out: [MP4Box] = []
        var i = 0
        while i + 8 <= bytes.count {
            var size = Int(MP4Bytes.u32(bytes, i))
            let type = MP4Bytes.string(bytes, i + 4)
            var header = 8
            if size == 1 {
                guard i + 16 <= bytes.count else { throw MP4Error.malformed("box size") }
                // A 64-bit size past Int.max trapped in Int(_:) (L6): anything
                // larger than what is left is malformed whatever its value.
                let large = MP4Bytes.u64(bytes, i + 8)
                guard large <= UInt64(bytes.count - i) else { throw MP4Error.malformed("box \(type)") }
                size = Int(large)
                header = 16
            } else if size == 0 {
                size = bytes.count - i
            }
            guard size >= header, size <= bytes.count - i else { throw MP4Error.malformed("box \(type)") }
            let body = Array(bytes[(i + header)..<(i + size)])
            var box = MP4Box(type: type)
            if containers.contains(type) {
                box.isContainer = true
                box.children = try parse(body, depth: depth + 1)
            } else {
                box.payload = body
            }
            out.append(box)
            i += size
        }
        return out
    }
}

enum MP4Bytes {
    static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) << 8 | UInt16(b[i + 1]) }
    static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) << 24 | UInt32(b[i + 1]) << 16 | UInt32(b[i + 2]) << 8 | UInt32(b[i + 3])
    }
    static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) << 32 | UInt64(u32(b, i + 4)) }
    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    static func be64(_ v: UInt64) -> [UInt8] { be32(UInt32(v >> 32)) + be32(UInt32(v & 0xFFFF_FFFF)) }
    static func string(_ b: [UInt8], _ i: Int) -> String {
        String(String.UnicodeScalarView(b[i..<(i + 4)].map { Unicode.Scalar($0) }))
    }
    static func fourCC(_ s: String) -> [UInt8] { s.unicodeScalars.prefix(4).map { UInt8(truncatingIfNeeded: $0.value) } }
}

/// The sample table of one track, decoded.
struct MP4SampleTable {
    /// The most samples a track may state (L6): 46 hours at 60 fps.
    static let maxSamples = 10_000_000

    var timescale: UInt32 = 0
    var handler = ""
    var sampleSizes: [UInt32] = []
    var dts: [Int64] = []
    var cts: [Int64] = []                       // composition offsets (0 when no ctts)
    var stsc: [(first: Int, perChunk: Int)] = []
    var chunkOffsets: [UInt64] = []
    var sampleEntryType = ""
    var avcC: [UInt8]?

    struct Chunk { var offset: UInt64; var firstSample: Int; var count: Int }

    /// Chunks with their samples, the stsc run for each found with a cursor.
    /// Searching the whole table for every chunk made a file of 20 000
    /// chunks and 10 000 stsc entries take minutes (security review
    /// 2026-12-02, L-1). The run for chunk c is still the last entry whose
    /// first chunk is at most c + 1.
    var chunks: [Chunk] {
        var out: [Chunk] = []
        out.reserveCapacity(chunkOffsets.count)
        let runs = stsc.enumerated().sorted { ($0.element.first, $0.offset) < ($1.element.first, $1.offset) }.map(\.element)
        var run = -1
        var sample = 0
        for (c, offset) in chunkOffsets.enumerated() {
            while run + 1 < runs.count, runs[run + 1].first <= c + 1 { run += 1 }
            let n = run >= 0 ? runs[run].perChunk : 0
            out.append(Chunk(offset: offset, firstSample: sample,
                             count: max(0, min(n, sampleSizes.count - sample))))
            sample = min(sample + n, sampleSizes.count)
        }
        return out
    }

    /// The track's samples together fit in the file. Each is distinct bytes
    /// of it, so more is a table that points chunks at the same bytes over
    /// and over: 1 MB samples in 20 000 chunks all at one offset made the
    /// caption reader walk 20 GB of a 1 MB file (L-1).
    func checkSampleBytes(fileSize: Int) throws {
        let total = sampleSizes.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total <= UInt64(fileSize) else { throw MP4Error.malformed("samples larger than the file") }
    }

    /// Presentation order of each sample (0-based rank by dts + composition offset).
    var presentationRank: [Int] {
        let pts = (0..<sampleSizes.count).map { dts[$0] + cts[$0] }
        let order = pts.indices.sorted { (pts[$0], $0) < (pts[$1], $1) }
        var rank = [Int](repeating: 0, count: pts.count)
        for (r, i) in order.enumerated() { rank[i] = r }
        return rank
    }

    init(trak: MP4Box) throws {
        guard let mdia = trak.child("mdia"), let minf = mdia.child("minf"), let stbl = minf.child("stbl") else {
            throw MP4Error.malformed("track")
        }
        if let h = mdia.child("hdlr"), h.payload.count >= 12 { handler = MP4Bytes.string(h.payload, 8) }
        if let m = mdia.child("mdhd") {
            // Version 1 carries 64-bit times, so the timescale sits further in;
            // an mdhd too short for its version was read past its end (L-1).
            let p = m.payload
            guard p.count >= 16, p[0] != 1 || p.count >= 24 else { throw MP4Error.malformed("mdhd") }
            timescale = p[0] == 1 ? MP4Bytes.u32(p, 20) : MP4Bytes.u32(p, 12)
        }
        if let s = stbl.child("stsd")?.payload, s.count >= 16 {
            sampleEntryType = MP4Bytes.string(s, 12)
            // Visual sample entry: 8-byte box header + 78 fixed bytes, then child boxes.
            let entrySize = Int(MP4Bytes.u32(s, 8))
            let childStart = 8 + 8 + 78
            if sampleEntryType == "avc1" || sampleEntryType == "avc3", childStart <= 8 + entrySize, 8 + entrySize <= s.count {
                for box in (try? MP4Box.parse(Array(s[childStart..<(8 + entrySize)]))) ?? [] where box.type == "avcC" {
                    avcC = box.payload
                }
            }
        }
        if let z = stbl.child("stsz")?.payload, z.count >= 12 {
            let constant = MP4Bytes.u32(z, 4)
            let count = Int(MP4Bytes.u32(z, 8))
            // A constant-size table states its count without listing it: cap
            // it (L6) — 10 million samples is 46 hours at 60 fps.
            guard count <= Self.maxSamples else { throw MP4Error.malformed("stsz") }
            if constant != 0 {
                sampleSizes = Array(repeating: constant, count: count)
            } else {
                guard z.count >= 12 + 4 * count else { throw MP4Error.malformed("stsz") }
                sampleSizes = (0..<count).map { MP4Bytes.u32(z, 12 + 4 * $0) }
            }
        }
        dts.reserveCapacity(sampleSizes.count)
        // Every table's stated entry count is bounded by the entries present:
        // looping to the stated count with a `where` on the bounds spun up to
        // 2^32 times on a one-entry table (L-1).
        func entries(_ p: [UInt8], size: Int) -> Int { min(Int(MP4Bytes.u32(p, 4)), (p.count - 8) / size) }
        if let t = stbl.child("stts")?.payload, t.count >= 8 {
            var time: Int64 = 0
            for e in 0..<entries(t, size: 8) {
                let n = Int(MP4Bytes.u32(t, 8 + 8 * e)), d = Int64(MP4Bytes.u32(t, 12 + 8 * e))
                // Never more times than samples, however many an entry claims.
                for _ in 0..<min(n, max(0, sampleSizes.count - dts.count)) { dts.append(time); time += d }
            }
        }
        if dts.count < sampleSizes.count { dts += [Int64](repeating: dts.last ?? 0, count: sampleSizes.count - dts.count) }
        cts = Array(repeating: 0, count: sampleSizes.count)
        if let c = stbl.child("ctts")?.payload, c.count >= 8 {
            var i = 0
            for e in 0..<entries(c, size: 8) where i < cts.count {
                let n = Int(MP4Bytes.u32(c, 8 + 8 * e)), off = Int64(Int32(bitPattern: MP4Bytes.u32(c, 12 + 8 * e)))
                // Never more than the samples left: an entry claiming 2^32
                // samples spun that many times each (37 hours for 1 MB, L-1).
                for _ in 0..<min(n, cts.count - i) { cts[i] = off; i += 1 }
            }
        }
        if let c = stbl.child("stsc")?.payload, c.count >= 8 {
            for e in 0..<entries(c, size: 12) {
                stsc.append((Int(MP4Bytes.u32(c, 8 + 12 * e)), Int(MP4Bytes.u32(c, 12 + 12 * e))))
            }
        }
        // Counts bounded by the bytes actually present: the stated count read
        // past the end of the box and crashed (L6).
        if let c = stbl.child("stco")?.payload, c.count >= 8 {
            let count = min(Int(MP4Bytes.u32(c, 4)), (c.count - 8) / 4)
            chunkOffsets = (0..<count).map { UInt64(MP4Bytes.u32(c, 8 + 4 * $0)) }
        } else if let c = stbl.child("co64")?.payload, c.count >= 8 {
            let count = min(Int(MP4Bytes.u32(c, 4)), (c.count - 8) / 8)
            chunkOffsets = (0..<count).map { MP4Bytes.u64(c, 8 + 8 * $0) }
        }
    }

    /// Bytes per NAL length prefix, from the avcC record.
    var nalLengthSize: Int? { avcC.flatMap { $0.count > 4 ? Int($0[4] & 3) + 1 : nil } }
}

/// A file opened for box-level work.
struct MP4File {
    let data: Data
    var topLevel: [(type: String, range: Range<Int>)] = []
    var moov: MP4Box

    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        moov = MP4Box(type: "moov")
        var i = 0
        var moovBox: MP4Box?
        while i + 8 <= data.count {
            var size = Int(be32(i))
            let type = String(String.UnicodeScalarView(data[(data.startIndex + i + 4)..<(data.startIndex + i + 8)].map { Unicode.Scalar($0) }))
            if size == 1 {
                guard i + 16 <= data.count else { throw MP4Error.malformed("box size") }
                // Past Int.max this trapped, and a size of Int.max overflowed
                // `i + size` (L-1): anything larger than what is left is
                // malformed whatever its value.
                let large = be64(i + 8)
                guard large <= UInt64(data.count - i) else { throw MP4Error.malformed("box \(type)") }
                size = Int(large)
            } else if size == 0 {
                size = data.count - i
            }
            guard size >= 8, size <= data.count - i else { throw MP4Error.malformed("box \(type)") }
            topLevel.append((type, i..<(i + size)))
            if type == "moov" {
                let header = be32(i) == 1 ? 16 : 8
                guard size >= header else { throw MP4Error.malformed("box moov") }
                let body = [UInt8](data[(data.startIndex + i + header)..<(data.startIndex + i + size)])
                var box = MP4Box(type: "moov", children: try MP4Box.parse(body))
                box.isContainer = true
                moovBox = box
            }
            if type == "moof" { throw MP4Error.fragmented }
            i += size
        }
        guard let m = moovBox, topLevel.contains(where: { $0.type == "ftyp" }) || topLevel.contains(where: { $0.type == "moov" }) else {
            throw MP4Error.notMP4
        }
        moov = m
    }

    private func be32(_ i: Int) -> UInt32 {
        let s = data.startIndex + i
        return UInt32(data[s]) << 24 | UInt32(data[s + 1]) << 16 | UInt32(data[s + 2]) << 8 | UInt32(data[s + 3])
    }
    private func be64(_ i: Int) -> UInt64 { UInt64(be32(i)) << 32 | UInt64(be32(i + 4)) }

    func bytes(_ offset: UInt64, _ length: Int) throws -> [UInt8] {
        // A co64 offset past Int.max trapped in Int(_:), and one near it
        // overflowed the sum (L-1).
        guard offset <= UInt64(data.count), length >= 0, length <= data.count - Int(offset) else {
            throw MP4Error.malformed("sample range")
        }
        let start = Int(offset)
        return [UInt8](data[(data.startIndex + start)..<(data.startIndex + start + length)])
    }

    var traks: [MP4Box] { moov.children.filter { $0.type == "trak" } }
}
