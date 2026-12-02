import Foundation
import AlphaSubCore

/// The shape of a keyed archive, checked before `NSKeyedUnarchiver` sees it.
///
/// The unarchiver recurses once per nested object, and so does the property
/// list parser under it, with no limit of their own: a `.mvtt` of arrays
/// nested a few thousand deep overflowed the stack (SIGSEGV — no exception
/// to catch), and one array referencing a cue a million times took two
/// minutes and 1.5 GB to import (security review 2026-12-02, L-1). This
/// walks the binary property list's own tables, iteratively, and refuses an
/// archive past the limits below. Real Annotation Edit projects are a few
/// dozen levels deep and hold at most tens of thousands of cues.
///
/// Every number here comes from the file, so the walk itself must not trap
/// or loop: counts are compared with what the data can hold before any
/// arithmetic uses them, and every reference read is charged to one budget.
enum KeyedArchiveShape {

    /// Longest chain of containers and object references from the root,
    /// counting each array, dictionary and UID hop. A cue's attributed text
    /// with its font sits about thirty deep.
    static let maxDepth = 160
    /// Objects in the property list.
    static let maxObjects = 1_000_000
    /// Entries in any one array, set or dictionary other than `$objects`.
    static let maxEntries = 100_000
    /// References read in the whole walk. Several table entries may point at
    /// one container, and each was its full list again: 2 000 entries over
    /// one list of 100 000 took two minutes. A real archive reads a few per
    /// object.
    static let maxReferences = 4_000_000
    /// Objects the property-list parser builds, counting a container once
    /// for every place it is referenced: the parser does not share them, so
    /// a root naming one 200 000-entry array under 2 000 keys made it build
    /// 400 million entries (19 s, 3 GB from 204 KB). UIDs are not followed
    /// here — the unarchiver decodes each archived object once.
    static let maxExpansion = 4_000_000

    enum ShapeError: Error { case refused(String) }

    /// The archive as a binary property list whose shape is within the
    /// limits; an XML one is depth-checked, parsed and re-encoded first.
    /// Nothing else is accepted: the old ASCII plist form has no markup for
    /// the depth check to see, and its parser recurses too.
    static func checked(_ data: Data) throws -> Data {
        if data.starts(with: Array("bplist00".utf8)) {
            try check(binary: data)
            return data
        }
        var first = data.startIndex
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { first += 3 }
        while first < data.endIndex, [0x20, 0x09, 0x0A, 0x0D].contains(data[first]) { first += 1 }
        guard first < data.endIndex, data[first] == UInt8(ascii: "<") else {
            throw ShapeError.refused("not a binary or XML property list")
        }
        // XML: refuse deep markup before the (recursive) plist parser runs.
        // The plist's own tags nest about four deep per archived level.
        try UntrustedXML.checkDepth(of: data, limit: maxDepth)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let parsed = try PropertyListSerialization.propertyList(from: data, format: &format)
        guard format == .xml else { throw ShapeError.refused("not a binary or XML property list") }
        let binary = try PropertyListSerialization.data(fromPropertyList: parsed, format: .binary, options: 0)
        try check(binary: binary)
        return binary
    }

    static func check(binary b: Data) throws {
        let bytes = [UInt8](b)
        let n = bytes.count
        func fail(_ why: String) -> ShapeError { .refused(why) }

        /// A big-endian unsigned field of 1 to 8 bytes lying wholly inside
        /// `0..<end`, as an Int.
        func uint(_ at: Int, _ size: Int, end: Int) throws -> Int {
            guard (1...8).contains(size), at >= 0, at <= end, size <= end - at else { throw fail("truncated") }
            var v: UInt64 = 0
            for k in 0..<size { v = v << 8 | UInt64(bytes[at + k]) }
            guard v <= UInt64(Int.max) else { throw fail("value out of range") }
            return Int(v)
        }

        guard n >= 8 + 32 else { throw fail("too short") }
        let trailer = n - 32
        let offsetSize = Int(bytes[trailer + 6]), refSize = Int(bytes[trailer + 7])
        guard (1...8).contains(offsetSize), (1...8).contains(refSize) else { throw fail("bad trailer") }
        let count = try uint(trailer + 8, 8, end: n), top = try uint(trailer + 16, 8, end: n)
        let tableAt = try uint(trailer + 24, 8, end: n)
        guard count >= 1, count <= maxObjects else { throw fail("\(count) objects") }
        // count ≤ 10^6 and offsetSize ≤ 8: the products below cannot overflow.
        guard top < count, tableAt >= 8, tableAt <= trailer, count <= (trailer - tableAt) / offsetSize else {
            throw fail("bad offset table")
        }

        var budget = maxReferences
        func charge(_ references: Int) throws {
            guard references <= budget else { throw fail("more than \(maxReferences) references") }
            budget -= references
        }

        /// A length or count after a marker: the low nibble, or — when it is
        /// 0xF — an int object that follows. Returns the value and where the
        /// object's body starts.
        func extent(at: Int, marker: UInt8) throws -> (value: Int, body: Int) {
            let nibble = Int(marker & 0x0F)
            guard nibble == 0x0F else { return (nibble, at + 1) }
            guard at + 1 < tableAt, bytes[at + 1] >> 4 == 0x1, bytes[at + 1] & 0x0F <= 3 else { throw fail("bad count") }
            let size = 1 << Int(bytes[at + 1] & 0x0F)
            return (try uint(at + 2, size, end: tableAt), at + 2 + size)
        }

        /// An object's marker position, its kind and — for a container — the
        /// position and number of its references. The count is checked
        /// against the bytes left BEFORE a dictionary's is doubled: a stated
        /// 2^63 − 1 pairs overflowed the doubling (79-byte file).
        func object(_ i: Int) throws -> (at: Int, marker: UInt8, refs: Int, refCount: Int) {
            let at = try uint(tableAt + i * offsetSize, offsetSize, end: tableAt + count * offsetSize)
            guard at >= 8, at < tableAt else { throw fail("object \(i) outside the data") }
            let marker = bytes[at]
            switch marker >> 4 {
            case 0xA, 0xB, 0xC, 0xD:
                let (stated, refs) = try extent(at: at, marker: marker)
                let perEntry = marker >> 4 == 0xD ? 2 : 1
                guard refs <= tableAt, stated <= (tableAt - refs) / refSize / perEntry else {
                    throw fail("container past the data")
                }
                return (at, marker, refs, stated * perEntry)
            default:
                return (at, marker, at + 1, 0)
            }
        }
        func ref(_ position: Int) throws -> Int {
            let r = try uint(position, refSize, end: tableAt)
            guard r < count else { throw fail("reference past the objects") }
            return r
        }
        /// The text of a string object (ASCII or UTF-16), or nil for any
        /// other kind. Only names are read here, so 256 characters is ample.
        func string(_ i: Int) throws -> String? {
            let o = try object(i)
            let kind = o.marker >> 4
            guard kind == 0x5 || kind == 0x6 else { return nil }
            let (length, start) = try extent(at: o.at, marker: o.marker)
            guard length <= 256 else { return nil }
            let byteCount = kind == 0x6 ? 2 * length : length
            guard start <= tableAt, byteCount <= tableAt - start else { throw fail("string past the data") }
            let raw = Data(bytes[start..<(start + byteCount)])
            return String(data: raw, encoding: kind == 0x6 ? .utf16BigEndian : .ascii) ?? ""
        }
        func isString(_ i: Int) throws -> Bool { [0x5, 0x6].contains(try object(i).marker >> 4) }

        // The root: a dictionary of a few keys, one of them `$objects` — the
        // array UIDs index into. Checked as a container first, and the first
        // `$objects` key is the only one taken: a root listing that key
        // thousands of times re-read the whole array for each.
        let root = try object(top)
        guard root.marker >> 4 == 0xD else { throw fail("not a keyed archive") }
        guard root.refCount <= 2 * maxEntries else { throw fail("a container of \(root.refCount) entries") }
        try charge(root.refCount)
        let pairs = root.refCount / 2
        var archivedID = -1
        for k in 0..<pairs {
            guard try string(ref(root.refs + k * refSize)) == "$objects" else { continue }
            archivedID = try ref(root.refs + (pairs + k) * refSize)
            break
        }
        guard archivedID >= 0 else { throw fail("not a keyed archive") }
        let list = try object(archivedID)
        guard list.marker >> 4 == 0xA else { throw fail("$objects is not an array") }
        try charge(list.refCount)
        let archived = try (0..<list.refCount).map { try ref(list.refs + $0 * refSize) }

        // Class descriptions: `$classname` a string and `$classes` an array
        // of strings, as the unarchiver's Swift delegate expects — a number
        // among the class names aborted the bridge (SIGABRT, not an
        // exception; 293 bytes). Each distinct object once.
        var seen = Set<Int>()
        for id in archived where seen.insert(id).inserted {
            let o = try object(id)
            guard o.marker >> 4 == 0xD, o.refCount > 0 else { continue }
            guard o.refCount <= 2 * maxEntries else { throw fail("a container of \(o.refCount) entries") }
            let keys = o.refCount / 2
            try charge(keys)
            for k in 0..<keys {
                let key = try ref(o.refs + k * refSize)
                guard try isString(key) else { continue }
                switch try string(key) {
                case "$classname":
                    guard try isString(ref(o.refs + (keys + k) * refSize)) else { throw fail("a class name that is not a string") }
                case "$classes":
                    let names = try object(ref(o.refs + (keys + k) * refSize))
                    guard names.marker >> 4 == 0xA, names.refCount <= maxEntries else { throw fail("class names that are not a list") }
                    try charge(names.refCount)
                    for c in 0..<names.refCount {
                        guard try isString(ref(names.refs + c * refSize)) else {
                            throw fail("a class name that is not a string")
                        }
                    }
                default:
                    break
                }
            }
        }

        var containerOffsets = Set<Int>()

        /// Children of an object: a container's entries, or the archived
        /// object a UID names (`uid` true). Every reference read is charged.
        func children(_ i: Int) throws -> (kids: [Int], uid: Bool) {
            let o = try object(i)
            if o.marker >> 4 == 0x8 {
                let uid = try uint(o.at + 1, Int(o.marker & 0x0F) + 1, end: tableAt)
                return (uid < archived.count ? [archived[uid]] : [], true)
            }
            guard o.refCount > 0 else { return ([], false) }
            guard i == archivedID || o.refCount <= maxEntries else {
                throw fail("a container of \(o.refCount) entries")
            }
            // A writer stores each container once; table entries sharing
            // one are a file built to make its list be read over and over.
            guard containerOffsets.insert(o.at).inserted else { throw fail("two objects share one container") }
            try charge(o.refCount)
            // Read in one tight loop: this is where the walk spends its time.
            var kids = [Int]()
            kids.reserveCapacity(o.refCount)
            try bytes.withUnsafeBufferPointer { b in
                var p = o.refs
                for _ in 0..<o.refCount {
                    var v = 0
                    for k in 0..<refSize { v = v << 8 | Int(b[p + k]) }
                    guard v < count else { throw fail("reference past the objects") }
                    kids.append(v)
                    p += refSize
                }
            }
            return (kids, false)
        }

        // Longest path from the root, iteratively, each object once. An edge
        // back to an object still on the path is a cycle the unarchiver
        // resolves to the object in progress; it adds no depth. On the way
        // back up, each container's expansion — what the plist parser builds
        // for it — is summed from its children's.
        var height = [Int32](repeating: -1, count: count)      // -1 new, -2 on the path
        var expansion = [Int](repeating: 0, count: count)
        let first = try children(top)
        var stack: [(node: Int, kids: [Int], uid: Bool, next: Int, best: Int32)] = [(top, first.kids, first.uid, 0, 0)]
        height[top] = -2
        while !stack.isEmpty {
            let last = stack.count - 1
            if stack[last].next < stack[last].kids.count {
                let child = stack[last].kids[stack[last].next]
                stack[last].next += 1
                switch height[child] {
                case -2: continue
                case -1:
                    guard stack.count < maxDepth else { throw fail("nested deeper than \(maxDepth)") }
                    height[child] = -2
                    let next = try children(child)
                    stack.append((child, next.kids, next.uid, 0, 0))
                default:
                    stack[last].best = max(stack[last].best, height[child])
                }
            } else {
                let done = stack.removeLast()
                let h = done.best + 1
                guard h <= Int32(maxDepth) else { throw fail("nested deeper than \(maxDepth)") }
                height[done.node] = h
                var size = 1
                if !done.uid {
                    for kid in done.kids {
                        size += expansion[kid]
                        guard size <= maxExpansion else { throw fail("expands past \(maxExpansion) objects") }
                    }
                }
                expansion[done.node] = size
                if !stack.isEmpty { stack[stack.count - 1].best = max(stack[stack.count - 1].best, h) }
            }
        }
    }
}
