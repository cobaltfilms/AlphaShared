import Foundation
import AlphaSubCore

// MARK: - CEA-608/708 in H.264 (MP4 / MOV)
//
// Captions travel in an ATSC A/72 SEI message (ITU-T T.35, user identifier
// "GA94", type 0x03) in each picture's access unit, one cc_data block per
// frame. Embedding rewrites the video samples with that SEI inserted before
// the first slice and rebuilds the sample tables; the picture data, the audio
// and every other track are copied byte for byte. Nothing is re-encoded.

public enum H264CaptionCarriage {

    public enum CarriageError: LocalizedError {
        case unsupportedFrameRate
        case sameFile

        public var errorDescription: String? {
            switch self {
            case .unsupportedFrameRate: return String(localized: "This video's frame rate cannot carry CEA-608/708 captions.")
            case .sameFile: return String(localized: "Choose a different file to write to.")
            }
        }
    }

    // MARK: Embed

    /// Writes `destination`: `source` with `track` embedded as 608 + 708 captions.
    /// `startTimecode` is the timecode of the first video frame (default 00:00:00:00),
    /// so cue times line up with the picture.
    public static func embed(_ track: Track, from source: URL, to destination: URL,
                             startTimecode: Timecode? = nil,
                             include608: Bool = true, include708: Bool = true) throws {
        guard source.standardizedFileURL != destination.standardizedFileURL else { throw CarriageError.sameFile }
        let file = try MP4File(url: source)
        let tables = try file.traks.map { try MP4SampleTable(trak: $0) }
        guard let v = videoTrackIndex(tables), let lengthSize = tables[v].nalLengthSize else { throw MP4Error.noAVCTrack }
        let video = tables[v]
        for table in tables { try table.checkSampleBytes(fileSize: file.data.count) }

        let rate = try frameRate(of: video, preferring: startTimecode)
        let start = startFrame(startTimecode, rate: rate)
        var byFrame: [Int64: [CCTriplet]] = [:]
        for f in try CEACaptionEncoder.frames(for: track, rate: rate, include608: include608, include708: include708) {
            byFrame[f.number] = f.triplets
        }

        let rank = video.presentationRank
        func rewrite(_ sample: Int, offset: UInt64) throws -> [UInt8] {
            let original = try file.bytes(offset, Int(video.sampleSizes[sample]))
            let triplets = byFrame[start + Int64(rank[sample])]
            return try rewriteSample(original, lengthSize: lengthSize, triplets: triplets)
        }

        // Pass 1: where every sample sits, and how big the video samples become.
        struct Located { var track: Int; var chunk: Int; var oldOffset: UInt64 }
        var located: [Located] = []
        let allChunks = tables.map(\.chunks)
        for (t, chunks) in allChunks.enumerated() {
            for (c, chunk) in chunks.enumerated() { located.append(Located(track: t, chunk: c, oldOffset: chunk.offset)) }
        }
        located.sort { $0.oldOffset < $1.oldOffset }

        // Every chunk is copied once, so chunks that share bytes multiply the
        // output: a small file whose audio chunks all sat at offset 0 wrote
        // 302 MB, and pushed the offsets past what stco holds (security
        // review 2026-12-02, L-1). Chunks must not overlap.
        var previousEnd: UInt64 = 0
        for item in located {
            let chunk = allChunks[item.track][item.chunk]
            let sizes = tables[item.track].sampleSizes
            let length = (chunk.firstSample..<(chunk.firstSample + chunk.count)).reduce(UInt64(0)) { $0 + UInt64(sizes[$1]) }
            guard length > 0 else { continue }
            let fileSize = UInt64(file.data.count)
            guard item.oldOffset <= fileSize, length <= fileSize - item.oldOffset else {
                throw MP4Error.malformed("chunk past the file")
            }
            guard item.oldOffset >= previousEnd else { throw MP4Error.malformed("overlapping chunks") }
            previousEnd = item.oldOffset + length
        }

        var newVideoSizes = video.sampleSizes
        for chunk in allChunks[v] {
            var offset = chunk.offset
            for s in chunk.firstSample..<(chunk.firstSample + chunk.count) {
                guard let size = UInt32(exactly: try rewrite(s, offset: offset).count) else {
                    throw MP4Error.malformed("sample \(s) too large")
                }
                newVideoSizes[s] = size
                offset += UInt64(video.sampleSizes[s])
            }
        }

        var relative: [[UInt64]] = tables.map { Array(repeating: 0, count: $0.chunkOffsets.count) }
        var cursor: UInt64 = 0
        for item in located {
            relative[item.track][item.chunk] = cursor
            let chunk = allChunks[item.track][item.chunk]
            let range = chunk.firstSample..<(chunk.firstSample + chunk.count)
            cursor += range.reduce(UInt64(0)) { $0 + UInt64(item.track == v ? newVideoSizes[$1] : tables[item.track].sampleSizes[$1]) }
        }
        let payloadLength = cursor
        let largeMdat = payloadLength + 8 > 0xFFFF_FFFF
        let mdatHeader: [UInt8] = largeMdat
            ? MP4Bytes.be32(1) + MP4Bytes.fourCC("mdat") + MP4Bytes.be64(payloadLength + 16)
            : MP4Bytes.be32(UInt32(payloadLength + 8)) + MP4Bytes.fourCC("mdat")

        // Everything before the media data except what is rebuilt.
        var preamble: [UInt8] = []
        for box in file.topLevel where !["moov", "mdat", "free", "skip", "wide"].contains(box.type) {
            preamble += [UInt8](file.data[(file.data.startIndex + box.range.lowerBound)..<(file.data.startIndex + box.range.upperBound)])
        }

        func buildMoov(base: UInt64, wide: Bool) -> [UInt8] {
            var moov = file.moov
            var trakSeen = 0
            for i in moov.children.indices where moov.children[i].type == "trak" {
                let t = trakSeen
                trakSeen += 1
                guard let mdia = moov.children[i].children.firstIndex(where: { $0.type == "mdia" }),
                      let minf = moov.children[i].children[mdia].children.firstIndex(where: { $0.type == "minf" }),
                      let stbl = moov.children[i].children[mdia].children[minf].children.firstIndex(where: { $0.type == "stbl" })
                else { continue }
                var table = moov.children[i].children[mdia].children[minf].children[stbl]
                let offsets = relative[t].map { $0 + base }
                var entries: [UInt8] = [0, 0, 0, 0] + MP4Bytes.be32(UInt32(offsets.count))
                if wide { for o in offsets { entries += MP4Bytes.be64(o) } } else { for o in offsets { entries += MP4Bytes.be32(UInt32(o)) } }
                let offsetBox = MP4Box(type: wide ? "co64" : "stco", payload: entries)
                table.children.removeAll { $0.type == "stco" || $0.type == "co64" }
                table.children.append(offsetBox)
                if t == v {
                    var sizes: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0] + MP4Bytes.be32(UInt32(newVideoSizes.count))
                    for s in newVideoSizes { sizes += MP4Bytes.be32(s) }
                    if let k = table.children.firstIndex(where: { $0.type == "stsz" }) {
                        table.children[k] = MP4Box(type: "stsz", payload: sizes)
                    }
                }
                // stbl children must keep stco/co64 last-but-order-insensitive; readers do not care.
                moov.children[i].children[mdia].children[minf].children[stbl] = table
            }
            return moov.serialized()
        }

        // 32-bit offsets when the last chunk's, written that way, still fits;
        // otherwise co64. Decided from the real maximum rather than guessed
        // from the file size, so `UInt32(_:)` in buildMoov can never trap.
        func base(wide: Bool) -> UInt64 {
            UInt64(preamble.count) + UInt64(buildMoov(base: 0, wide: wide).count) + UInt64(mdatHeader.count)
        }
        let wide = largeMdat || base(wide: false) + payloadLength > 0xFFFF_FFFF
        let moovSize = UInt64(buildMoov(base: 0, wide: wide).count)
        let moov = buildMoov(base: base(wide: wide), wide: wide)
        precondition(UInt64(moov.count) == moovSize, "moov size must not depend on the offsets")

        // Pass 2: write.
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        FileManager.default.createFile(atPath: temporary.path, contents: nil)
        let out = try FileHandle(forWritingTo: temporary)
        do {
            defer { try? out.close() }
            try out.write(contentsOf: Data(preamble + moov + mdatHeader))
            var buffer = Data()
            func flush() throws { if !buffer.isEmpty { try out.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) } }
            for item in located {
                let chunk = allChunks[item.track][item.chunk]
                var offset = chunk.offset
                for s in chunk.firstSample..<(chunk.firstSample + chunk.count) {
                    let size = Int(tables[item.track].sampleSizes[s])
                    buffer.append(item.track == v ? Data(try rewrite(s, offset: offset)) : Data(try file.bytes(offset, size)))
                    offset += UInt64(size)
                    if buffer.count > 4 << 20 { try flush() }
                }
            }
            try flush()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.removeItem(at: destination)     // moveItem reports a real failure
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    // MARK: Probe

    /// Frame count and rate of the first H.264 track.
    public static func info(of url: URL) throws -> (frames: Int, rate: FrameRate) {
        let file = try MP4File(url: url)
        let tables = try file.traks.map { try MP4SampleTable(trak: $0) }
        guard let v = videoTrackIndex(tables) else { throw MP4Error.noAVCTrack }
        return (tables[v].sampleSizes.count, try frameRate(of: tables[v], preferring: nil))
    }

    // MARK: Extract

    /// The caption tracks (CC1…CC4, 708 services) found in the video's SEI messages.
    public static func extract(from url: URL, startTimecode: Timecode? = nil,
                               language: LanguageCode? = nil) throws -> [Track] {
        let file = try MP4File(url: url)
        let tables = try file.traks.map { try MP4SampleTable(trak: $0) }
        guard let v = videoTrackIndex(tables), let lengthSize = tables[v].nalLengthSize else { throw MP4Error.noAVCTrack }
        let video = tables[v]
        try video.checkSampleBytes(fileSize: file.data.count)
        let rate = try frameRate(of: video, preferring: startTimecode)
        let start = startFrame(startTimecode, rate: rate)
        let rank = video.presentationRank

        var timed: [(rank: Int, triplets: [CCTriplet])] = []
        for chunk in video.chunks {
            var offset = chunk.offset
            for s in chunk.firstSample..<(chunk.firstSample + chunk.count) {
                let size = Int(video.sampleSizes[s])
                let triplets = try captionTriplets(in: try file.bytes(offset, size), lengthSize: lengthSize)
                if !triplets.isEmpty { timed.append((rank[s], triplets)) }
                offset += UInt64(size)
            }
        }
        timed.sort { $0.rank < $1.rank }
        let packets = timed.map { (time: Timecode(totalFrames: start + Int64($0.rank), frameRate: rate), triplets: $0.triplets) }
        return CEACaptionDecoder.tracks(from: packets, frameRate: rate, language: language, origin: "h264")
    }

    // MARK: Samples

    private static func videoTrackIndex(_ tables: [MP4SampleTable]) -> Int? {
        tables.firstIndex { $0.handler == "vide" && ($0.sampleEntryType == "avc1" || $0.sampleEntryType == "avc3") && $0.nalLengthSize != nil }
    }

    private static func frameRate(of t: MP4SampleTable, preferring tc: Timecode?) throws -> FrameRate {
        guard t.dts.count > 1, t.dts[1] > t.dts[0], t.timescale > 0 else { throw CarriageError.unsupportedFrameRate }
        let fps = Double(t.timescale) / Double(t.dts[1] - t.dts[0])
        if let tc = tc, abs(tc.frameRate.value - fps) < 0.01, CDP.rateCode(for: tc.frameRate) != nil { return tc.frameRate }
        for r in [FrameRate.fps23_976, .fps24, .fps25, .fps29_97_ndf, .fps30, .fps50, .fps59_94_ndf, .fps60]
        where abs(r.value - fps) < 0.01 { return r }
        throw CarriageError.unsupportedFrameRate
    }

    private static func startFrame(_ tc: Timecode?, rate: FrameRate) -> Int64 {
        guard let tc = tc else { return 0 }
        return tc.frameRate == rate ? tc.totalFrames : Timecode.fromSeconds(tc.seconds, frameRate: rate, rounding: .nearest).totalFrames
    }

    private static func nalUnits(_ sample: [UInt8], lengthSize: Int) throws -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0
        while i + lengthSize <= sample.count {
            var n = 0
            for k in 0..<lengthSize { n = n << 8 | Int(sample[i + k]) }
            i += lengthSize
            guard n >= 0, i + n <= sample.count else { throw MP4Error.malformed("NAL unit") }
            out.append(Array(sample[i..<(i + n)]))
            i += n
        }
        return out
    }

    /// The sample with its A/72 caption SEI replaced by `triplets` (or removed when nil).
    static func rewriteSample(_ sample: [UInt8], lengthSize: Int, triplets: [CCTriplet]?) throws -> [UInt8] {
        let nals = try nalUnits(sample, lengthSize: lengthSize).filter { !isCaptionSEI($0) }
        var out: [UInt8] = []
        var inserted = triplets == nil
        func append(_ nal: [UInt8]) {
            var prefix: [UInt8] = []
            for k in stride(from: lengthSize - 1, through: 0, by: -1) { prefix.append(UInt8((nal.count >> (8 * k)) & 0xFF)) }
            out += prefix + nal
        }
        for nal in nals {
            let type = nal.first.map { $0 & 0x1F } ?? 0
            if !inserted, (1...5).contains(type), let t = triplets {
                append(seiNAL(t))
                inserted = true
            }
            append(nal)
        }
        if !inserted, let t = triplets { append(seiNAL(t)) }
        return out
    }

    // MARK: SEI

    private static let a72Header: [UInt8] = [0xB5, 0x00, 0x31, 0x47, 0x41, 0x39, 0x34, 0x03]

    static func seiNAL(_ triplets: [CCTriplet]) -> [UInt8] {
        var payload = a72Header + [0x40 | UInt8(triplets.count & 0x1F), 0xFF]
        for t in triplets { payload += [t.headerByte, t.d1, t.d2] }
        payload.append(0xFF)
        return [0x06] + escape([0x04, UInt8(payload.count)] + payload + [0x80])
    }

    /// Emulation prevention: 00 00 0x (x ≤ 3) → 00 00 03 0x.
    private static func escape(_ rbsp: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for b in rbsp {
            if zeros >= 2, b <= 3 { out.append(0x03); zeros = 0 }
            out.append(b)
            zeros = b == 0 ? zeros + 1 : 0
        }
        return out
    }

    private static func unescape(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var out: [UInt8] = []
        var zeros = 0
        for b in bytes {
            if zeros >= 2, b == 0x03 { zeros = 0; continue }
            out.append(b)
            zeros = b == 0 ? zeros + 1 : 0
        }
        return out
    }

    /// The A/72 payload of a SEI NAL, if it carries one.
    private static func a72Payload(_ nal: [UInt8]) -> [UInt8]? {
        guard let h = nal.first, h & 0x1F == 6 else { return nil }
        let r = unescape(nal.dropFirst())
        var i = 0
        while i + 2 <= r.count, r[i] != 0x80 {
            var type = 0
            while i < r.count, r[i] == 0xFF { type += 255; i += 1 }
            guard i < r.count else { return nil }
            type += Int(r[i]); i += 1
            var size = 0
            while i < r.count, r[i] == 0xFF { size += 255; i += 1 }
            guard i < r.count else { return nil }
            size += Int(r[i]); i += 1
            guard i + size <= r.count else { return nil }
            if type == 4, size >= a72Header.count + 2, Array(r[i..<(i + a72Header.count)]) == a72Header {
                return Array(r[(i + a72Header.count)..<(i + size)])
            }
            i += size
        }
        return nil
    }

    /// True for a SEI whose only message is the A/72 caption data, which embedding replaces.
    private static func isCaptionSEI(_ nal: [UInt8]) -> Bool {
        guard let payload = a72Payload(nal) else { return false }
        return unescape(nal.dropFirst()).count <= 2 + a72Header.count + payload.count + 1 + 3
    }

    static func captionTriplets(in sample: [UInt8], lengthSize: Int) throws -> [CCTriplet] {
        var out: [CCTriplet] = []
        for nal in try nalUnits(sample, lengthSize: lengthSize) {
            guard let p = a72Payload(nal), p.count >= 2, p[0] & 0x40 != 0 else { continue }
            let count = Int(p[0] & 0x1F)
            var i = 2                                           // flags, em_data
            for _ in 0..<count where i + 3 <= p.count {
                let h = p[i]
                out.append(CCTriplet(valid: h & 0x04 != 0, type: h & 0x03, d1: p[i + 1], d2: p[i + 2]))
                i += 3
            }
        }
        return out
    }
}
