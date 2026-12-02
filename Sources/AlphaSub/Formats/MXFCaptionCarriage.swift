import Foundation
import CryptoKit
import AlphaSubCore

// MARK: - CEA-608/708 in MXF OP1a (SMPTE ST 436 ANC data track)
//
// Captions travel as an ancillary-data element in every content package: a
// SMPTE 436M element holding one ANC packet (DID 61h, SDID 01h) whose payload
// is the CDP that MCC files carry. Embedding re-flows the file: the metadata
// gains a data track, descriptor and essence-container label, every content
// package gains the element, KAG fill is recomputed, the index tables are
// re-pointed and the partition packs and RIP are rewritten. Picture and sound
// bytes are copied untouched.
//
// Supported: frame-wrapped OP1a whose file package already uses a
// MultipleDescriptor (picture + sound). Clip-wrapped and single-essence files
// are refused rather than guessed at.

public enum MXFCaptionCarriage {

    public enum MXFError: LocalizedError {
        case notMXF
        case unsupported(String)
        case malformed(String)
        case sameFile

        public var errorDescription: String? {
            switch self {
            case .notMXF: return String(localized: "This is not an MXF file.")
            case .unsupported(let why): return String(localized: "This MXF layout is not supported (\(why)).")
            case .malformed(let what): return String(localized: "The MXF file is damaged (\(what)).")
            case .sameFile: return String(localized: "Choose a different file to write to.")
            }
        }
    }

    // MARK: Constants (ST 436 / ST 379, as written by FFmpeg's MXF muxer)

    private static let ancContainerLabel: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x04, 0x01, 0x01, 0x0A, 0x0D, 0x01, 0x03, 0x01, 0x02, 0x0E, 0x00, 0x00]
    private static let ancElementKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x02, 0x01, 0x01, 0x0D, 0x01, 0x03, 0x01, 0x17, 0x01, 0x02, 0x01]
    private static let ancDescriptorKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x53, 0x01, 0x01, 0x0D, 0x01, 0x01, 0x01, 0x01, 0x01, 0x5C, 0x00]
    private static let dataDefinition: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x04, 0x01, 0x01, 0x01, 0x01, 0x03, 0x02, 0x02, 0x03, 0x00, 0x00, 0x00]
    private static let fillKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x01, 0x01, 0x01, 0x01, 0x03, 0x01, 0x02, 0x10, 0x01, 0x00, 0x00, 0x00]
    private static let ripKey: [UInt8] = [0x06, 0x0E, 0x2B, 0x34, 0x02, 0x05, 0x01, 0x01, 0x0D, 0x01, 0x02, 0x01, 0x01, 0x11, 0x01, 0x00]

    // MARK: KLV

    private struct KLV {
        var key: [UInt8]
        var start: Int
        var valueStart: Int
        var length: Int
        var end: Int { valueStart + length }
    }

    private static func readKLV(_ d: Data, at i: Int) -> KLV? {
        guard i >= 0, i + 17 <= d.count else { return nil }
        var p = i + 16
        let first = Int(d[p])
        p += 1
        var length = first
        if first >= 0x80 {
            let n = first & 0x7F
            guard n >= 1, n <= 8, p + n <= d.count else { return nil }
            length = 0
            for k in 0..<n { length = length << 8 | Int(d[p + k]) }
            p += n
        }
        // `length <= d.count - p`, not `p + length <= d.count`: an eight-byte
        // BER length of Int.max overflowed the sum (security review
        // 2026-12-02, L-1).
        guard length >= 0, length <= d.count - p else { return nil }
        return KLV(key: [UInt8](d[i..<(i + 16)]), start: i, valueStart: p, length: length)
    }

    /// An index segment's IndexStartPosition or IndexDuration (MXF Position
    /// and Length, both Int64). Clamped to 0...2^40 — no file has a trillion
    /// edit units — so that sums with entry numbers cannot overflow, which
    /// `Int(UInt64)` and the sums did on a crafted value (L-1).
    /// A four-byte property value, or nil when the property is shorter.
    private static func u32(_ v: [UInt8]?) -> UInt32? {
        guard let v, v.count >= 4 else { return nil }
        return MP4Bytes.u32(v, 0)
    }

    private static func indexPosition(_ v: [UInt8]) -> Int {
        guard v.count >= 8 else { return 0 }
        return Int(min(max(Int64(bitPattern: MP4Bytes.u64(v, 0)), 0), 1 << 40))
    }

    private static func ber4(_ n: Int) -> [UInt8] { [0x83, UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] }

    private enum Kind {
        case partition(type: UInt8)
        case primer, fill, index, rip, structural
        case content(rank: Int, number: UInt8, isData: Bool)
        case other
    }

    private static func kind(_ k: [UInt8]) -> Kind {
        guard k.count == 16, k[0] == 0x06, k[1] == 0x0E, k[2] == 0x2B, k[3] == 0x34 else { return .other }
        if k[4] == 0x02, k[5] == 0x05, k[8] == 0x0D, k[9] == 0x01, k[10] == 0x02, k[11] == 0x01 {
            switch k[13] {
            case 0x02, 0x03, 0x04: return .partition(type: k[13])
            case 0x05: return .primer
            case 0x11: return .rip
            default: return .other
            }
        }
        if k[4] == 0x01, k[8] == 0x03, k[9] == 0x01, k[10] == 0x02, k[11] == 0x10 { return .fill }
        if k[4] == 0x02, k[5] == 0x53, k[8] == 0x0D, k[9] == 0x01, k[10] == 0x02, k[13] == 0x10 { return .index }
        if k[4] == 0x02, k[5] == 0x53, k[8] == 0x0D, k[9] == 0x01, k[10] == 0x01 { return .structural }
        if k[8] == 0x0D, k[9] == 0x01, k[10] == 0x03, k[11] == 0x01 {
            let rank: Int
            switch k[12] {
            case 0x04, 0x14: rank = 0
            case 0x05, 0x15: rank = 1
            case 0x06, 0x16: rank = 2
            case 0x07, 0x17: rank = 3
            case 0x18: rank = 4
            default: return .other
            }
            return .content(rank: rank, number: k[15], isData: rank == 3)
        }
        return .other
    }

    // MARK: Partition pack

    private struct Pack {
        var major: UInt16, minor: UInt16, kag: UInt32
        var thisPartition: UInt64, previous: UInt64, footer: UInt64
        var headerByteCount: UInt64, indexByteCount: UInt64
        var indexSID: UInt32
        var bodyOffset: UInt64
        var bodySID: UInt32
        var operationalPattern: [UInt8]
        var essenceContainers: [[UInt8]]

        init?(_ v: [UInt8]) {
            guard v.count >= 88 else { return nil }
            major = MP4Bytes.u16(v, 0); minor = MP4Bytes.u16(v, 2); kag = MP4Bytes.u32(v, 4)
            thisPartition = MP4Bytes.u64(v, 8); previous = MP4Bytes.u64(v, 16); footer = MP4Bytes.u64(v, 24)
            headerByteCount = MP4Bytes.u64(v, 32); indexByteCount = MP4Bytes.u64(v, 40)
            indexSID = MP4Bytes.u32(v, 48); bodyOffset = MP4Bytes.u64(v, 52); bodySID = MP4Bytes.u32(v, 60)
            operationalPattern = Array(v[64..<80])
            let n = Int(MP4Bytes.u32(v, 80)), size = Int(MP4Bytes.u32(v, 84))
            guard size == 16, 88 + n * 16 <= v.count else { return nil }
            essenceContainers = (0..<n).map { Array(v[(88 + $0 * 16)..<(104 + $0 * 16)]) }
        }

        func serialized(key: [UInt8]) -> [UInt8] {
            var v: [UInt8] = []
            v += [UInt8(major >> 8), UInt8(major & 0xFF), UInt8(minor >> 8), UInt8(minor & 0xFF)]
            v += MP4Bytes.be32(kag) + MP4Bytes.be64(thisPartition) + MP4Bytes.be64(previous) + MP4Bytes.be64(footer)
            v += MP4Bytes.be64(headerByteCount) + MP4Bytes.be64(indexByteCount) + MP4Bytes.be32(indexSID)
            v += MP4Bytes.be64(bodyOffset) + MP4Bytes.be32(bodySID) + operationalPattern
            v += MP4Bytes.be32(UInt32(essenceContainers.count)) + MP4Bytes.be32(16) + essenceContainers.flatMap { $0 }
            return key + ber4(v.count) + v
        }
    }

    // MARK: File layout

    private struct Partition {
        var key: [UInt8]
        var pack: Pack
        var klvs: [KLV]                     // everything after the pack, up to the next partition
    }

    private static func scan(_ d: Data) throws -> [Partition] {
        var parts: [Partition] = []
        var i = 0
        while let k = readKLV(d, at: i) {
            switch kind(k.key) {
            case .partition:
                guard let pack = Pack([UInt8](d[k.valueStart..<k.end])) else { throw MXFError.malformed("partition pack") }
                parts.append(Partition(key: k.key, pack: pack, klvs: []))
            case .rip:
                return parts
            default:
                guard !parts.isEmpty else { throw MXFError.notMXF }
                parts[parts.count - 1].klvs.append(k)
            }
            i = k.end
        }
        if parts.isEmpty { throw MXFError.notMXF }
        return parts
    }

    /// Groups content-package elements into edit units: a new unit starts when the
    /// item ordering (system, picture, sound, data) stops increasing.
    private static func editUnits(_ klvs: [KLV]) -> [[KLV]] {
        var units: [[KLV]] = []
        var last: (rank: Int, number: UInt8)?
        for k in klvs {
            guard case .content(let rank, let number, _) = kind(k.key) else { continue }
            if let l = last, rank > l.rank || (rank == l.rank && number > l.number) {
                units[units.count - 1].append(k)
            } else {
                units.append([k])
            }
            last = (rank, number)
        }
        return units
    }

    // MARK: Probe

    /// Content-package count and frame rate of the file.
    public static func info(of url: URL) throws -> (frames: Int, rate: FrameRate) {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        let parts = try scan(d)
        var rate: [UInt8]?
        for p in parts {
            for k in p.klvs {
                guard case .structural = kind(k.key), let set = MXFSet(d, k), set.classByte == 0x3B,
                      let r = set.prop(0x4B01), rate == nil else { continue }
                rate = r
            }
        }
        guard let editRate = rate else { throw MXFError.malformed("no edit rate") }
        return (originalUnits(parts).count, try frameRate(fromEditRate: editRate, hint: nil))
    }

    // MARK: Extract

    /// The caption tracks found in the file's ANC data elements.
    public static func extract(from url: URL, startTimecode: Timecode? = nil,
                               language: LanguageCode? = nil) throws -> [Track] {
        let d = try Data(contentsOf: url, options: .alwaysMapped)
        let parts = try scan(d)
        var unit = -1
        var last: (rank: Int, number: UInt8)?
        var found: [(unit: Int, packet: CDPPacket)] = []
        for part in parts {
            for k in part.klvs {
                guard case .content(let rank, let number, _) = kind(k.key) else { continue }
                if let l = last, rank > l.rank || (rank == l.rank && number > l.number) {} else { unit += 1 }
                last = (rank, number)
                guard rank == 3 else { continue }
                for cdp in ancCDPs([UInt8](d[k.valueStart..<k.end])) { if let p = CDP.parse(cdp) { found.append((unit, p)) } }
            }
        }
        guard let first = found.first else { return [] }
        let dropFrame = startTimecode?.frameRate.isDropFrame ?? false
        guard let rate = CDP.frameRate(forCode: first.packet.rateCode, dropFrame: dropFrame) else { throw MXFError.unsupported("frame rate") }
        let start = startTimecode.map { $0.frameRate == rate ? $0.totalFrames : Timecode.fromSeconds($0.seconds, frameRate: rate, rounding: .nearest).totalFrames } ?? 0
        let timed = found.map { (time: Timecode(totalFrames: start + Int64($0.unit), frameRate: rate), triplets: $0.packet.triplets) }
        return CEACaptionDecoder.tracks(from: timed, frameRate: rate, language: language, origin: "mxf")
    }

    /// The CDPs inside a SMPTE 436M element.
    private static func ancCDPs(_ e: [UInt8]) -> [[UInt8]] {
        guard e.count >= 2 else { return [] }
        var out: [[UInt8]] = []
        var i = 2
        for _ in 0..<Int(MP4Bytes.u16(e, 0)) {
            guard i + 14 <= e.count else { break }
            let sampleCoding = e[i + 3]
            let length = Int(MP4Bytes.u32(e, i + 6))
            i += 14
            guard i + length <= e.count else { break }
            // 8-bit codings store DID, SDID, DC, then the user data words.
            if (4...6).contains(sampleCoding) || (10...12).contains(sampleCoding), length >= 3, e[i] == 0x61, e[i + 1] == 0x01 {
                let dc = Int(e[i + 2])
                if 3 + dc <= length { out.append(Array(e[(i + 3)..<(i + 3 + dc)])) }
            }
            i += length
        }
        return out
    }

    private static func ancElement(cdp: [UInt8]) -> [UInt8] {
        let dc = cdp.count
        var array: [UInt8] = [0x61, 0x01, UInt8(dc)] + cdp
        while array.count % 4 != 0 { array.append(0) }
        var body: [UInt8] = [0, 1]                                      // one packet
        body += [0, 9, 1, 4]                                            // line 9, VANC frame, 8-bit luma
        body += [UInt8((3 + dc) >> 8), UInt8((3 + dc) & 0xFF)]
        body += MP4Bytes.be32(UInt32(array.count)) + MP4Bytes.be32(1) + array
        return ancElementKey + ber4(body.count) + body
    }

    // MARK: Metadata sets

    private struct MXFSet {
        var key: [UInt8]
        var props: [(tag: UInt16, value: [UInt8])]

        init(key: [UInt8], props: [(UInt16, [UInt8])]) { self.key = key; self.props = props.map { ($0.0, $0.1) } }

        init?(_ d: Data, _ k: KLV) {
            key = k.key
            props = []
            var i = k.valueStart
            while i + 4 <= k.end {
                let tag = UInt16(d[i]) << 8 | UInt16(d[i + 1])
                let n = Int(d[i + 2]) << 8 | Int(d[i + 3])
                guard i + 4 + n <= k.end else { return nil }
                props.append((tag, [UInt8](d[(i + 4)..<(i + 4 + n)])))
                i += 4 + n
            }
        }

        func prop(_ tag: UInt16) -> [UInt8]? { props.first { $0.tag == tag }?.value }
        mutating func set(_ tag: UInt16, _ value: [UInt8]) {
            if let i = props.firstIndex(where: { $0.tag == tag }) { props[i].value = value } else { props.append((tag, value)) }
        }
        var uid: [UInt8]? { prop(0x3C0A) }
        var classByte: UInt8 { key[14] }

        func serialized() -> [UInt8] {
            let body = props.flatMap { [UInt8($0.tag >> 8), UInt8($0.tag & 0xFF), UInt8($0.value.count >> 8), UInt8($0.value.count & 0xFF)] + $0.value }
            return key + MXFCaptionCarriage.ber4(body.count) + body
        }
    }

    private static func batch(_ v: [UInt8]?) -> [[UInt8]] {
        guard let v = v, v.count >= 8 else { return [] }
        let n = Int(MP4Bytes.u32(v, 0))
        guard v.count >= 8 + 16 * n else { return [] }
        return (0..<n).map { Array(v[(8 + 16 * $0)..<(24 + 16 * $0)]) }
    }

    private static func makeBatch(_ items: [[UInt8]]) -> [UInt8] {
        MP4Bytes.be32(UInt32(items.count)) + MP4Bytes.be32(16) + items.flatMap { $0 }
    }

    /// Deterministic ids, so the header and footer copies of the metadata agree.
    private static func derivedUID(_ seed: [UInt8], _ label: String) -> [UInt8] {
        Array(SHA256.hash(data: Data(seed + Array(label.utf8))).prefix(16))
    }

    /// Adds the ANC track, descriptor and container label. Returns the file's edit rate.
    private static func addANCTrack(to sets: inout [MXFSet], primerTags: Set<UInt16>) throws -> [UInt8] {
        for tag: UInt16 in [0x3006, 0x3001, 0x3004, 0x3C0A, 0x4801, 0x4804, 0x4803] where !primerTags.contains(tag) {
            throw MXFError.unsupported("the primer pack lacks tag \(String(tag, radix: 16))")
        }
        func index(ofUID u: [UInt8]) -> Int? { sets.firstIndex { $0.uid == u } }

        // Already carrying our track (embedding again replaces the elements, not the track).
        if sets.contains(where: { $0.key == ancDescriptorKey }) {
            return sets.lazy.compactMap { $0.prop(0x4B01) }.first ?? [0, 0, 0, 25, 0, 0, 0, 1]
        }

        // The file package: a source package whose descriptor is a MultipleDescriptor.
        guard let fileIdx = sets.firstIndex(where: { s in
            s.classByte == 0x37 && s.prop(0x4701).flatMap(index(ofUID:)).map { sets[$0].classByte == 0x44 } == true
        }) else { throw MXFError.unsupported("the file package needs a multiple descriptor (picture and sound)") }
        guard let matIdx = sets.firstIndex(where: { $0.classByte == 0x36 }) else { throw MXFError.malformed("no material package") }

        func tracks(of pkg: Int) -> [Int] { batch(sets[pkg].prop(0x4403)).compactMap(index(ofUID:)) }
        func isPicture(track t: Int) -> Bool {
            guard let seq = sets[t].prop(0x4803).flatMap(index(ofUID:)), let dd = sets[seq].prop(0x0201), dd.count == 16 else { return false }
            return dd[11] == 0x02 && dd[12] == 0x01
        }
        guard let fileVideo = tracks(of: fileIdx).first(where: isPicture),
              let matVideo = tracks(of: matIdx).first(where: isPicture)
        else { throw MXFError.unsupported("no picture track") }

        // A property is as long as the file says: an empty TrackID was read
        // past its end, and a TrackID of 0xFFFFFFFF overflowed the + 1
        // (security review 2026-12-02, L-1).
        func trackID(_ t: Int) -> UInt32 { u32(sets[t].prop(0x4801)) ?? 0 }
        func nextID(_ pkg: Int) throws -> UInt32 {
            let (next, overflow) = (tracks(of: pkg).map(trackID).max() ?? 0).addingReportingOverflow(1)
            guard !overflow else { throw MXFError.unsupported("no free track ID") }
            return next
        }
        let newFileID = try nextID(fileIdx)
        let newMatID = try nextID(matIdx)
        let seed = sets[fileIdx].uid ?? []
        let editRate = sets[fileVideo].prop(0x4B01) ?? [0, 0, 0, 25, 0, 0, 0, 1]

        func clone(track t: Int, trackID id: UInt32, trackNumber: UInt32?, tag: String) throws -> [MXFSet] {
            guard let seqIdx = sets[t].prop(0x4803).flatMap(index(ofUID:)),
                  let clipUID = batch(sets[seqIdx].prop(0x1001)).first, let clipIdx = index(ofUID: clipUID)
            else { throw MXFError.malformed("track structure") }
            var track = sets[t], seq = sets[seqIdx], clip = sets[clipIdx]
            let trackUID = derivedUID(seed, tag + "track"), seqUID = derivedUID(seed, tag + "seq"), clipUID2 = derivedUID(seed, tag + "clip")
            track.set(0x3C0A, trackUID); track.set(0x4801, MP4Bytes.be32(id)); track.set(0x4803, seqUID)
            if let n = trackNumber { track.set(0x4804, MP4Bytes.be32(n)) }
            track.props.removeAll { $0.tag == 0x4802 }
            seq.set(0x3C0A, seqUID); seq.set(0x0201, dataDefinition); seq.set(0x1001, makeBatch([clipUID2]))
            clip.set(0x3C0A, clipUID2); clip.set(0x0201, dataDefinition)
            return [track, seq, clip]
        }

        var added = try clone(track: fileVideo, trackID: newFileID, trackNumber: 0x1701_0201, tag: "file")
        var matSets = try clone(track: matVideo, trackID: newMatID, trackNumber: nil, tag: "mat")
        matSets[2].set(0x1102, MP4Bytes.be32(newFileID))                // material clip → the new file track

        let descUID = derivedUID(seed, "anc-descriptor")
        let descriptor = MXFSet(key: ancDescriptorKey, props: [
            (0x3C0A, descUID), (0x3006, MP4Bytes.be32(newFileID)), (0x3001, editRate), (0x3004, ancContainerLabel),
        ])
        added += matSets + [descriptor]

        // Attach: tracks to both packages, descriptor to the multiple descriptor.
        let fileTrackUID = added[0].uid!, matTrackUID = matSets[0].uid!
        sets[fileIdx].set(0x4403, makeBatch(batch(sets[fileIdx].prop(0x4403)) + [fileTrackUID]))
        sets[matIdx].set(0x4403, makeBatch(batch(sets[matIdx].prop(0x4403)) + [matTrackUID]))
        if let multi = sets[fileIdx].prop(0x4701).flatMap(index(ofUID:)) {
            sets[multi].set(0x3F01, makeBatch(batch(sets[multi].prop(0x3F01)) + [descUID]))
        }
        if let preface = sets.firstIndex(where: { $0.classByte == 0x2F }) {
            let existing = batch(sets[preface].prop(0x3B0A))
            if !existing.contains(ancContainerLabel) { sets[preface].set(0x3B0A, makeBatch(existing + [ancContainerLabel])) }
        }
        sets += added
        return editRate
    }

    // MARK: Embed

    public static func embed(_ track: Track, from source: URL, to destination: URL,
                             startTimecode: Timecode? = nil,
                             include608: Bool = true, include708: Bool = true) throws {
        guard source.standardizedFileURL != destination.standardizedFileURL else { throw MXFError.sameFile }
        let d = try Data(contentsOf: source, options: .alwaysMapped)
        let parts = try scan(d)
        guard parts.contains(where: { $0.pack.bodySID != 0 }) else { throw MXFError.malformed("no essence") }
        // KAG fill is allocated up to one KAG long; a stated KAG of 2^32 was
        // a 4 GB fill per partition (L-1). Real files use 1 to 4096.
        guard parts.allSatisfy({ $0.pack.kag <= 1 << 20 }) else { throw MXFError.unsupported("a KAG over 1 MB") }
        let unitPositions = originalUnits(parts)
        guard !unitPositions.isEmpty else { throw MXFError.unsupported("no content packages") }
        // An index that counts more edit units than there are content packages means
        // clip-wrapped essence, which has no per-frame slot to add an element to.
        var indexedUnits = 0
        for p in parts {
            for k in p.klvs {
                guard case .index = kind(k.key), let set = MXFSet(d, k), let n = set.prop(0x3F0D), n.count == 8 else { continue }
                let startPosition = set.prop(0x3F0C).map(indexPosition) ?? 0
                indexedUnits = max(indexedUnits, startPosition + indexPosition(n))
            }
        }
        if indexedUnits > unitPositions.count { throw MXFError.unsupported("clip-wrapped essence") }

        // Header metadata: the first partition that carries it.
        func metadataKLVs(_ p: Partition) -> [KLV] {
            guard p.pack.headerByteCount > 0 else { return [] }
            return p.klvs.filter { if case .primer = kind($0.key) { return true }; if case .structural = kind($0.key) { return true }; return false }
        }
        guard let metaPart = parts.first(where: { !metadataKLVs($0).isEmpty }),
              let primerKLV = metadataKLVs(metaPart).first(where: { if case .primer = kind($0.key) { return true }; return false })
        else { throw MXFError.malformed("no header metadata") }
        let hasOurElements = parts.contains { $0.klvs.contains { $0.key == ancElementKey } }
        let hasDescriptor = metadataKLVs(metaPart).contains { $0.key == ancDescriptorKey }
        if hasDescriptor && !hasOurElements { throw MXFError.unsupported("the file already has a different ANC track") }
        let primerValue = [UInt8](d[primerKLV.valueStart..<primerKLV.end])
        let primerTags = Set(stride(from: 8, to: primerValue.count - 17, by: 18).map { MP4Bytes.u16(primerValue, $0) })

        var probe = metadataKLVs(metaPart).compactMap { k -> MXFSet? in if case .structural = kind(k.key) { return MXFSet(d, k) }; return nil }
        let editRateBytes = try addANCTrack(to: &probe, primerTags: primerTags)
        let rate = try frameRate(fromEditRate: editRateBytes, hint: startTimecode)
        guard let code = CDP.rateCode(for: rate) else { throw MXFError.unsupported("frame rate") }
        let start = startTimecode.map { $0.frameRate == rate ? $0.totalFrames : Timecode.fromSeconds($0.seconds, frameRate: rate, rounding: .nearest).totalFrames } ?? 0

        var byFrame: [Int64: [CCTriplet]] = [:]
        for f in try CEACaptionEncoder.frames(for: track, rate: rate, include608: include608, include708: include708) { byFrame[f.number] = f.triplets }
        let idle = [CCTriplet.field1Null, .field2Null] + Array(repeating: CCTriplet.padding, count: CDP.tripletCount(forCode: code) - 2)
        func anc(unit n: Int) -> [UInt8] {
            let frame = start + Int64(n)
            let cdp = CDP.build(triplets: byFrame[frame] ?? idle, rate: rate, sequence: UInt16(truncatingIfNeeded: n),
                                timecode: Timecode(totalFrames: frame, frameRate: rate))
            return ancElement(cdp: cdp)
        }

        // The rewrite runs twice: once to learn where everything lands, once to write it.
        let convention = detectConvention(d, parts, unitPositions)
        let plan = try rewrite(d, parts, sink: nil, plan: nil, convention: convention, primerTags: primerTags, anc: anc)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        FileManager.default.createFile(atPath: temporary.path, contents: nil)
        let out = try FileHandle(forWritingTo: temporary)
        do {
            defer { try? out.close() }
            try rewrite(d, parts, sink: out, plan: plan, convention: convention, primerTags: primerTags, anc: anc)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    private static func frameRate(fromEditRate r: [UInt8], hint: Timecode?) throws -> FrameRate {
        guard r.count == 8 else { throw MXFError.malformed("edit rate") }
        let num = Double(Int32(bitPattern: MP4Bytes.u32(r, 0))), den = Double(Int32(bitPattern: MP4Bytes.u32(r, 4)))
        guard den > 0 else { throw MXFError.malformed("edit rate") }
        let fps = num / den
        if let h = hint, abs(h.frameRate.value - fps) < 0.01, CDP.rateCode(for: h.frameRate) != nil { return h.frameRate }
        for c in [FrameRate.fps23_976, .fps24, .fps25, .fps29_97_ndf, .fps30, .fps50, .fps59_94_ndf, .fps60] where abs(c.value - fps) < 0.01 { return c }
        throw MXFError.unsupported("frame rate \(fps)")
    }

    // MARK: Re-flow

    /// Where an index table points for each edit unit. Writers disagree, so it is
    /// read from the original index and applied to the new positions.
    private enum IndexConvention {
        case fromFirstElement       // distance from the first content package's first element
        case fillStart              // start of the fill that precedes the content package
        case elementAbsolute        // position of the content package's first element in the stream
    }

    /// Stream positions of one edit unit: its first element, and the fill before it (or the element itself).
    private struct UnitPosition { var element: UInt64; var fill: UInt64 }

    private static func offset(_ u: UnitPosition, first: UnitPosition, _ c: IndexConvention) -> UInt64 {
        switch c {
        // Positions restart per BodySID, so a crafted second stream can sit
        // before the first unit: the UInt64 difference trapped (L-1).
        case .fromFirstElement: return u.element >= first.element ? u.element - first.element : 0
        case .fillStart: return u.fill
        case .elementAbsolute: return u.element
        }
    }

    /// Positions of every edit unit in the original, counting essence-region bytes per BodySID.
    private static func originalUnits(_ parts: [Partition]) -> [UnitPosition] {
        var units: [UnitPosition] = []
        var stream: [UInt32: UInt64] = [:]
        var last: (rank: Int, number: UInt8)?
        for p in parts where p.pack.bodySID != 0 {
            var pos = stream[p.pack.bodySID] ?? 0
            var fillStart: UInt64?
            for k in essenceRegion(p) {
                let size = UInt64(k.end - k.start)
                if case .fill = kind(k.key) { fillStart = fillStart ?? pos; pos += size; continue }
                if case .content(let rank, let number, _) = kind(k.key) {
                    let continues = last.map { rank > $0.rank || (rank == $0.rank && number > $0.number) } ?? false
                    if !continues { units.append(UnitPosition(element: pos, fill: fillStart ?? pos)) }
                    last = (rank, number)
                }
                fillStart = nil
                pos += size
            }
            stream[p.pack.bodySID] = pos
        }
        return units
    }

    /// The index convention that reproduces every VBR entry of the original, if there are any.
    private static func detectConvention(_ d: Data, _ parts: [Partition], _ units: [UnitPosition]) -> IndexConvention {
        var entries: [(unit: Int, offset: UInt64)] = []
        for p in parts {
            for k in p.klvs {
                guard case .index = kind(k.key), let set = MXFSet(d, k), let array = set.prop(0x3F0A), array.count >= 8 else { continue }
                let count = Int(MP4Bytes.u32(array, 0)), stride = Int(MP4Bytes.u32(array, 4))
                let startPosition = set.prop(0x3F0C).map(indexPosition) ?? 0
                // count × stride can pass Int.max when both are near 2^32 (L-1).
                let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
                guard stride >= 11, !overflow, array.count - 8 >= bytes else { continue }
                for e in 0..<count { entries.append((startPosition + e, MP4Bytes.u64(array, 8 + e * stride + 3))) }
            }
        }
        guard let first = units.first, !entries.isEmpty else { return .fromFirstElement }
        for c in [IndexConvention.fromFirstElement, .fillStart, .elementAbsolute] {
            if entries.allSatisfy({ $0.unit < units.count && offset(units[$0.unit], first: first, c) == $0.offset }) { return c }
        }
        return .fromFirstElement
    }

    private struct Layout {
        var partitionOffsets: [UInt64] = []
        var footerOffset: UInt64 = 0
        var units: [UnitPosition] = []
    }

    private final class Output {
        private let handle: FileHandle?
        private var buffer = Data()
        private(set) var count: UInt64 = 0
        init(_ h: FileHandle?) { handle = h }
        func write(_ b: [UInt8]) throws {
            count += UInt64(b.count)
            guard let h = handle else { return }
            buffer.append(contentsOf: b)
            if buffer.count > 4 << 20 { try h.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
        }
        func flush() throws {
            if let h = handle, !buffer.isEmpty { try h.write(contentsOf: buffer); buffer.removeAll() }
        }
    }

    private static func fill(toAlign pos: Int, kag: Int) -> [UInt8] {
        guard kag > 1 else { return [] }
        var pad = kag - (pos % kag)
        if pad == kag { return [] }
        if pad < 20 { pad += kag }
        return fillKey + ber4(pad - 20) + [UInt8](repeating: 0, count: pad - 20)
    }

    /// The KLVs of a partition that follow its pack, split into the regions the pack describes.
    private struct Regions {
        var leadingFill1 = false, metadata: [KLV] = [], metadataEndsInFill = false
        var leadingFill2 = false, index: [KLV] = [], indexEndsInFill = false
        var essence: [KLV] = []
    }

    private static func regions(of p: Partition) -> Regions {
        var r = Regions()
        var items = p.klvs[...]
        func skipFills() -> Bool {
            var any = false
            while let f = items.first, case .fill = kind(f.key) { items = items.dropFirst(); any = true }
            return any
        }
        func take(_ bytes: UInt64, into list: inout [KLV]) -> Bool {
            var consumed: UInt64 = 0, endsInFill = false
            while consumed < bytes, let k = items.first {
                items = items.dropFirst()
                consumed += UInt64(k.end - k.start)
                if case .fill = kind(k.key) { endsInFill = true } else { list.append(k); endsInFill = false }
            }
            return endsInFill
        }
        r.leadingFill1 = skipFills()
        if p.pack.headerByteCount > 0 { r.metadataEndsInFill = take(p.pack.headerByteCount, into: &r.metadata) }
        r.leadingFill2 = skipFills()
        if p.pack.indexByteCount > 0 { r.indexEndsInFill = take(p.pack.indexByteCount, into: &r.index) }
        r.essence = Array(items)
        return r
    }

    private static func essenceRegion(_ p: Partition) -> [KLV] { regions(of: p).essence }

    /// Re-flows the file into `sink` (or just measures it when `sink` is nil).
    /// `plan` is the measurement from the first run, needed to repoint the index tables.
    @discardableResult
    private static func rewrite(_ d: Data, _ parts: [Partition], sink: FileHandle?, plan: Layout?,
                                convention: IndexConvention, primerTags: Set<UInt16>,
                                anc: (Int) -> [UInt8]) throws -> Layout {
        var layout = Layout()
        let out = Output(sink)
        var unitCounter = 0
        var streamBytes: [UInt32: UInt64] = [:]
        var currentUnit: (rank: Int, number: UInt8)?

        for (pi, part) in parts.enumerated() {
            let kag = Int(max(part.pack.kag, 1))
            let isEssence = part.pack.bodySID != 0
            let r = regions(of: part)
            var pack = part.pack
            layout.partitionOffsets.append(out.count)
            if let plan = plan {
                pack.thisPartition = plan.partitionOffsets[pi]
                pack.previous = pi == 0 ? 0 : plan.partitionOffsets[pi - 1]
                pack.footer = plan.footerOffset
            }
            if !pack.essenceContainers.contains(ancContainerLabel) { pack.essenceContainers.append(ancContainerLabel) }
            if isEssence { pack.bodyOffset = streamBytes[pack.bodySID] ?? 0 }

            // Metadata, transformed identically wherever it appears.
            var metadata: [[UInt8]] = []
            if !r.metadata.isEmpty {
                var sets: [MXFSet] = []
                var order: [(raw: [UInt8]?, set: Int?)] = []
                for k in r.metadata {
                    if case .structural = kind(k.key), let s = MXFSet(d, k) { order.append((nil, sets.count)); sets.append(s) }
                    else { order.append(([UInt8](d[k.start..<k.end]), nil)) }
                }
                let original = sets.count
                _ = try addANCTrack(to: &sets, primerTags: primerTags)
                for o in order { metadata.append(o.raw ?? sets[o.set!].serialized()) }
                for s in sets[original...] { metadata.append(s.serialized()) }
            }

            // Everything after the pack, with fills recomputed. The pack's own length
            // is final here, so alignment (relative to the partition start) is exact.
            var pos = pack.serialized(key: part.key).count
            var body: [[UInt8]] = []
            func add(_ b: [UInt8]) { body.append(b); pos += b.count }
            func align(_ needed: Bool) { if needed { add(fill(toAlign: pos, kag: kag)) } }

            align(r.leadingFill1)
            let metadataStart = pos
            metadata.forEach(add)
            align(r.metadataEndsInFill)
            pack.headerByteCount = UInt64(pos - metadataStart)

            align(r.leadingFill2)
            let indexStart = pos
            for k in r.index {
                let raw = [UInt8](d[k.start..<k.end])
                add(try plan.map { try repointIndex(raw, units: $0.units, convention: convention) } ?? raw)
            }
            align(r.indexEndsInFill)
            pack.indexByteCount = UInt64(pos - indexStart)

            // Essence: a writer either aligns every element or only each content package.
            let essenceBase = pos
            let streamStart = streamBytes[pack.bodySID] ?? 0
            let units = editUnits(r.essence)
            // Judged by the element the new one will follow: if the writer put a fill in
            // front of the last element of a content package, it aligns every element.
            var perElementFill = false
            if let u = units.first, u.count > 1, let last = u.last,
               let i = r.essence.firstIndex(where: { $0.start == last.start }), i > 0,
               case .fill = kind(r.essence[i - 1].key) { perElementFill = true }

            var open = false, pendingFill = false, fillStart: Int?
            func closeUnit() {
                guard open else { return }
                align(perElementFill)
                add(anc(unitCounter))
                unitCounter += 1
                open = false
            }
            for k in r.essence {
                if case .fill = kind(k.key) { fillStart = fillStart ?? pos; pendingFill = true; continue }
                if k.key == ancElementKey { continue }                      // replaced below
                if isEssence, case .content(let rank, let number, _) = kind(k.key) {
                    let continues = currentUnit.map { rank > $0.rank || (rank == $0.rank && number > $0.number) } ?? false
                    if !continues {
                        closeUnit()
                        let fillPos = fillStart ?? pos
                        // The element lands after any alignment fill the writer put in front of it.
                        let elementPos = pos + (pendingFill ? fill(toAlign: pos, kag: kag).count : 0)
                        layout.units.append(UnitPosition(element: streamStart + UInt64(elementPos - essenceBase),
                                                         fill: streamStart + UInt64(fillPos - essenceBase)))
                        open = true
                    }
                    currentUnit = (rank, number)
                }
                align(pendingFill)
                pendingFill = false
                fillStart = nil
                add([UInt8](d[k.start..<k.end]))
            }
            if isEssence { closeUnit() }
            align(pendingFill)

            if isEssence { streamBytes[pack.bodySID, default: 0] += UInt64(pos - essenceBase) }
            try out.write(pack.serialized(key: part.key))
            for b in body { try out.write(b) }
        }

        if let f = parts.indices.last(where: { if case .partition(let t) = kind(parts[$0].key) { return t == 0x04 }; return false }) {
            layout.footerOffset = layout.partitionOffsets[f]
        }
        var rip: [UInt8] = []
        for (i, p) in parts.enumerated() { rip += MP4Bytes.be32(p.pack.bodySID) + MP4Bytes.be64(layout.partitionOffsets[i]) }
        try out.write(ripKey + ber4(rip.count + 4) + rip + MP4Bytes.be32(UInt32(16 + 4 + rip.count + 4)))
        try out.flush()
        return layout
    }

    /// Rewrites an index segment's stream offsets (VBR) or edit-unit byte count (CBR).
    private static func repointIndex(_ raw: [UInt8], units: [UnitPosition], convention: IndexConvention) throws -> [UInt8] {
        var p = 17
        if raw[16] >= 0x80 { p += Int(raw[16] & 0x7F) }
        var props: [(tag: UInt16, value: [UInt8])] = []
        var i = p
        while i + 4 <= raw.count {
            let tag = UInt16(raw[i]) << 8 | UInt16(raw[i + 1]), n = Int(raw[i + 2]) << 8 | Int(raw[i + 3])
            guard i + 4 + n <= raw.count else { break }
            props.append((tag, Array(raw[(i + 4)..<(i + 4 + n)])))
            i += 4 + n
        }
        guard let first = units.first else { return raw }
        let startPosition = props.first { $0.tag == 0x3F0C }.map { indexPosition($0.value) } ?? 0
        for k in props.indices {
            switch props[k].tag {
            case 0x3F05 where (u32(props[k].value) ?? 0) != 0:
                let sizes = Set(zip(units.dropFirst(), units).map { $0.element - $1.element })
                guard sizes.count == 1, let size = sizes.first else {
                    throw MXFError.unsupported("variable edit-unit size under a constant-rate index")
                }
                props[k].value = MP4Bytes.be32(UInt32(size))
            case 0x3F0A:
                var v = props[k].value
                guard v.count >= 8 else { break }
                let count = Int(MP4Bytes.u32(v, 0)), stride = Int(MP4Bytes.u32(v, 4))
                // Only the entries present: looping to the stated count with
                // a bounds `where` spun up to 2^32 times (L-1). An entry is
                // never shorter than 11 bytes.
                guard stride >= 11 else { break }
                let present = v.count >= 19 ? (v.count - 19) / stride + 1 : 0
                for e in 0..<min(count, present) {
                    let unit = startPosition + e
                    guard unit < units.count else { throw MXFError.malformed("index entry beyond the essence") }
                    let o = MP4Bytes.be64(offset(units[unit], first: first, convention))
                    for b in 0..<8 { v[8 + e * stride + 3 + b] = o[b] }
                }
                props[k].value = v
            default: break
            }
        }
        let body = props.flatMap { [UInt8($0.tag >> 8), UInt8($0.tag & 0xFF), UInt8($0.value.count >> 8), UInt8($0.value.count & 0xFF)] + $0.value }
        return Array(raw[0..<16]) + ber4(body.count) + body
    }
}
