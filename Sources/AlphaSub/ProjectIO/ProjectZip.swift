import Foundation
import Compression

/// Reads named entries out of a zip archive in memory, with hard caps on what
/// they inflate to.
///
/// What `ProjectArchive` needs from the archives `ditto -c -k` writes (and
/// Finder's Compress, and `zip`): stored or deflated entries, sizes in the
/// central directory (ditto leaves them out of the local headers), and the
/// ZIP64 extra field for any size or offset that does not fit in 32 bits.
/// Nothing is written to disk.
///
/// The caps count bytes actually produced, not the sizes the archive states:
/// those are the archive's own say-so, and `ditto -x` inflated a stream that
/// claimed 1 000 bytes to 50 MB without a word.
enum ProjectZip {

    enum ZipError: LocalizedError {
        case unreadable
        case tooLarge(String)

        var errorDescription: String? {
            switch self {
            case .unreadable:
                return String(localized: "Could not read the project archive — it may be corrupt.")
            case .tooLarge(let name):
                return String(localized: "This project archive is too large to open (\(name)).")
            }
        }
    }

    /// The entries named in `limits` that the archive holds, each inflated
    /// to at most its own limit. One that would pass it — or what is left of
    /// `maxTotalBytes` — is not returned: its name is in `tooLarge`, and the
    /// caller decides whether that is fatal.
    static func read(_ limits: [String: Int], from url: URL,
                     maxTotalBytes: Int) throws -> (entries: [String: Data], tooLarge: Set<String>) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { throw ZipError.unreadable }
        return try read(limits, from: data, maxTotalBytes: maxTotalBytes)
    }

    static func read(_ limits: [String: Int], from data: Data,
                     maxTotalBytes: Int) throws -> (entries: [String: Data], tooLarge: Set<String>) {
        let zip = Bytes(data: data)
        let (count, directoryOffset) = try zip.centralDirectory()

        var out: [String: Data] = [:]
        var tooLarge = Set<String>()
        var budget = maxTotalBytes
        var pos = directoryOffset
        for _ in 0..<count {
            guard zip.has(pos, 46), zip.u32(pos) == 0x0201_4B50 else { throw ZipError.unreadable }
            let method = zip.u16(pos + 10)
            let crc = UInt32(zip.u32(pos + 16))
            var compressed = zip.u32(pos + 20)
            var size = zip.u32(pos + 24)
            let nameLength = zip.u16(pos + 28)
            let extraLength = zip.u16(pos + 30)
            let commentLength = zip.u16(pos + 32)
            var local = zip.u32(pos + 42)
            guard zip.has(pos + 46, nameLength + extraLength) else { throw ZipError.unreadable }
            let name = String(bytes: zip.slice(pos + 46, nameLength), encoding: .utf8)
            let extra = pos + 46 + nameLength
            pos += 46 + nameLength + extraLength + commentLength

            guard let name, let entryLimit = limits[name], out[name] == nil, !tooLarge.contains(name) else { continue }
            // ZIP64: a field that does not fit in 32 bits is 0xFFFFFFFF here
            // and its real value is in the extra field, in this order.
            if size == 0xFFFF_FFFF || compressed == 0xFFFF_FFFF || local == 0xFFFF_FFFF {
                guard let wide = zip.zip64(extra: extra, length: extraLength) else { throw ZipError.unreadable }
                var k = 0
                func next() throws -> Int {
                    guard k < wide.count else { throw ZipError.unreadable }
                    defer { k += 1 }
                    return wide[k]
                }
                if size == 0xFFFF_FFFF { size = try next() }
                if compressed == 0xFFFF_FFFF { compressed = try next() }
                if local == 0xFFFF_FFFF { local = try next() }
            }

            guard zip.has(local, 30), zip.u32(local) == 0x0403_4B50 else { throw ZipError.unreadable }
            let start = local + 30 + zip.u16(local + 26) + zip.u16(local + 28)
            guard zip.has(start, compressed) else { throw ZipError.unreadable }
            let limit = min(entryLimit, budget)

            let bytes: Data
            do {
                switch method {
                case 0:
                    guard compressed <= limit else { throw ZipError.tooLarge(name) }
                    bytes = zip.data(start, compressed)
                case 8:
                    bytes = try inflate(zip.data(start, compressed), limit: limit, name: name)
                default:
                    throw ZipError.unreadable
                }
            } catch ZipError.tooLarge {
                tooLarge.insert(name)
                continue
            }
            guard CRC32.checksum(bytes) == crc else { throw ZipError.unreadable }
            budget -= bytes.count
            out[name] = bytes
        }
        return (out, tooLarge)
    }

    /// Raw deflate, stopping with an error the moment the output passes `limit`.
    static func inflate(_ input: Data, limit: Int, name: String) throws -> Data {
        var output = Data()
        let chunk = 1 << 20
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { buffer.deallocate() }
        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
                == COMPRESSION_STATUS_OK else { throw ZipError.unreadable }
        defer { compression_stream_destroy(streamPointer) }

        try input.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
            streamPointer.pointee.src_ptr = source.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(buffer)
            streamPointer.pointee.src_size = source.count
            while true {
                streamPointer.pointee.dst_ptr = buffer
                streamPointer.pointee.dst_size = chunk
                let status = compression_stream_process(streamPointer, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - streamPointer.pointee.dst_size
                guard output.count + produced <= limit else { throw ZipError.tooLarge(name) }
                output.append(buffer, count: produced)
                switch status {
                case COMPRESSION_STATUS_END: return
                case COMPRESSION_STATUS_OK:
                    // No progress with no input left: a truncated stream.
                    if produced == 0 && streamPointer.pointee.src_size == 0 { throw ZipError.unreadable }
                default: throw ZipError.unreadable
                }
            }
        }
        return output
    }

    /// Little-endian reads over the archive, each one bounds-checked by the
    /// caller through `has`.
    private struct Bytes {
        let data: Data
        func has(_ offset: Int, _ count: Int) -> Bool {
            offset >= 0 && count >= 0 && offset <= data.count && count <= data.count - offset
        }
        func byte(_ i: Int) -> Int { Int(data[data.startIndex + i]) }
        func u16(_ i: Int) -> Int { byte(i) | byte(i + 1) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
        func slice(_ i: Int, _ n: Int) -> Data { data.subdata(in: (data.startIndex + i)..<(data.startIndex + i + n)) }
        func data(_ i: Int, _ n: Int) -> Data { slice(i, n) }

        /// Entry count and offset of the central directory, through the
        /// ZIP64 end record when the classic one says so.
        func centralDirectory() throws -> (count: Int, offset: Int) {
            guard data.count >= 22 else { throw ZipError.unreadable }
            // The end record is the last one in the file: only a comment, up
            // to 64 KB, may follow it.
            var eocd = -1
            var i = data.count - 22
            while i >= max(0, data.count - 22 - 0xFFFF) {
                if u32(i) == 0x0605_4B50 { eocd = i; break }
                i -= 1
            }
            guard eocd >= 0 else { throw ZipError.unreadable }
            var count = u16(eocd + 10)
            var offset = u32(eocd + 16)
            if count == 0xFFFF || offset == 0xFFFF_FFFF {
                // ZIP64 end-of-central-directory locator, just before.
                let locator = eocd - 20
                guard has(locator, 20), u32(locator) == 0x0706_4B50 else { throw ZipError.unreadable }
                let record64 = u64(locator + 8)
                guard record64 <= UInt64(data.count), has(Int(record64), 56),
                      u32(Int(record64)) == 0x0606_4B50 else { throw ZipError.unreadable }
                let wideCount = u64(Int(record64) + 32), wideOffset = u64(Int(record64) + 48)
                guard wideCount <= UInt64(data.count / 46), wideOffset <= UInt64(data.count) else {
                    throw ZipError.unreadable
                }
                count = Int(wideCount)
                offset = Int(wideOffset)
            }
            // Each directory entry is at least 46 bytes: a count the file
            // cannot hold is a lie.
            guard has(offset, 0), count <= (data.count - offset) / 46 else { throw ZipError.unreadable }
            return (count, offset)
        }

        /// The 64-bit values of a ZIP64 extra field (header 0x0001), in order.
        func zip64(extra start: Int, length: Int) -> [Int]? {
            var p = start
            let end = start + length
            while p + 4 <= end {
                let id = u16(p), size = u16(p + 2)
                guard p + 4 + size <= end else { return nil }
                if id == 0x0001 {
                    var values: [Int] = []
                    var q = p + 4
                    while q + 8 <= p + 4 + size {
                        let v = u64(q)
                        guard v <= UInt64(Int.max) else { return nil }
                        values.append(Int(v))
                        q += 8
                    }
                    return values
                }
                p += 4 + size
            }
            return nil
        }
    }
}

/// CRC-32 (ISO 3309), table-driven: the project's own entries are checked
/// the way `ditto` checked them.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            table.withUnsafeBufferPointer { t in
                for byte in raw { crc = t[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}
