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
enum KeyedArchiveShape {

    /// Longest chain of containers and object references from the root,
    /// counting each array, dictionary and UID hop. A cue's attributed text
    /// with its font sits about thirty deep.
    static let maxDepth = 160
    /// Objects in the property list.
    static let maxObjects = 1_000_000
    /// Entries in any one array, set or dictionary other than `$objects`.
    static let maxEntries = 100_000

    enum ShapeError: Error { case refused(String) }

    /// The archive as a binary property list whose shape is within the
    /// limits; an XML one is depth-checked, parsed and re-encoded first.
    static func checked(_ data: Data) throws -> Data {
        if data.starts(with: Array("bplist00".utf8)) {
            try check(binary: data)
            return data
        }
        // XML: refuse deep markup before the (recursive) plist parser runs.
        // The plist's own tags nest about four deep per archived level.
        try UntrustedXML.checkDepth(of: data, limit: maxDepth)
        let parsed = try PropertyListSerialization.propertyList(from: data, format: nil)
        let binary = try PropertyListSerialization.data(fromPropertyList: parsed, format: .binary, options: 0)
        try check(binary: binary)
        return binary
    }

    static func check(binary b: Data) throws {
        let bytes = [UInt8](b)
        let n = bytes.count
        func fail(_ why: String) -> ShapeError { .refused(why) }
        func uint(_ at: Int, _ size: Int) throws -> Int {
            guard size >= 1, size <= 8, at >= 0, at + size <= n else { throw fail("truncated") }
            var v: UInt64 = 0
            for k in 0..<size { v = v << 8 | UInt64(bytes[at + k]) }
            guard v <= UInt64(Int.max) else { throw fail("value out of range") }
            return Int(v)
        }

        guard n >= 8 + 32 else { throw fail("too short") }
        let trailer = n - 32
        let offsetSize = Int(bytes[trailer + 6]), refSize = Int(bytes[trailer + 7])
        let count = try uint(trailer + 8, 8), top = try uint(trailer + 16, 8)
        let tableAt = try uint(trailer + 24, 8)
        guard (1...8).contains(offsetSize), (1...8).contains(refSize) else { throw fail("bad trailer") }
        guard count >= 1, count <= maxObjects else { throw fail("\(count) objects") }
        guard top < count, tableAt >= 8, tableAt <= trailer, count <= (trailer - tableAt) / offsetSize else {
            throw fail("bad offset table")
        }

        /// An object's marker position, its kind and — for a container — the
        /// position and number of its references.
        func object(_ i: Int) throws -> (at: Int, marker: UInt8, refs: Int, refCount: Int) {
            let at = try uint(tableAt + i * offsetSize, offsetSize)
            guard at >= 8, at < tableAt else { throw fail("object \(i) outside the data") }
            let marker = bytes[at]
            var refCount = 0, refs = at + 1
            switch marker >> 4 {
            case 0xA, 0xB, 0xC, 0xD:
                refCount = Int(marker & 0x0F)
                if refCount == 0x0F {
                    guard at + 1 < tableAt, bytes[at + 1] >> 4 == 0x1 else { throw fail("bad count") }
                    let size = 1 << Int(bytes[at + 1] & 0x0F)
                    refCount = try uint(at + 2, size)
                    refs = at + 2 + size
                }
                if marker >> 4 == 0xD { refCount *= 2 }
                guard refCount <= (tableAt - refs) / refSize else { throw fail("container past the data") }
            default:
                break
            }
            return (at, marker, refs, refCount)
        }
        func ref(_ position: Int) throws -> Int {
            let r = try uint(position, refSize)
            guard r < count else { throw fail("reference past the objects") }
            return r
        }
        func asciiString(_ i: Int) throws -> String? {
            let o = try object(i)
            guard o.marker >> 4 == 0x5 else { return nil }
            var length = Int(o.marker & 0x0F), start = o.at + 1
            if length == 0x0F {
                guard o.at + 1 < tableAt, bytes[o.at + 1] >> 4 == 0x1 else { return nil }
                let size = 1 << Int(bytes[o.at + 1] & 0x0F)
                length = try uint(o.at + 2, size)
                start = o.at + 2 + size
            }
            guard length <= 64, start + length <= tableAt else { return nil }
            return String(bytes: bytes[start..<(start + length)], encoding: .ascii)
        }

        // `$objects`: the array UIDs index into. Its own size is bounded by
        // the object count, not by `maxEntries`.
        let root = try object(top)
        guard root.marker >> 4 == 0xD else { throw fail("not a keyed archive") }
        let pairs = root.refCount / 2
        var archived: [Int] = []
        var archivedID = -1
        for k in 0..<pairs {
            guard try asciiString(ref(root.refs + k * refSize)) == "$objects" else { continue }
            archivedID = try ref(root.refs + (pairs + k) * refSize)
            let list = try object(archivedID)
            guard list.marker >> 4 == 0xA else { throw fail("$objects is not an array") }
            archived = try (0..<list.refCount).map { try ref(list.refs + $0 * refSize) }
        }
        guard archivedID >= 0 else { throw fail("not a keyed archive") }

        /// Children of an object: a container's entries, or the archived
        /// object a UID names.
        func children(_ i: Int) throws -> [Int] {
            let o = try object(i)
            if o.marker >> 4 == 0x8 {
                let uid = try uint(o.at + 1, Int(o.marker & 0x0F) + 1)
                return uid < archived.count ? [archived[uid]] : []
            }
            guard o.refCount > 0 else { return [] }
            guard i == archivedID || o.refCount <= maxEntries else {
                throw fail("a container of \(o.refCount) entries")
            }
            return try (0..<o.refCount).map { try ref(o.refs + $0 * refSize) }
        }

        // Longest path from the root, iteratively, each object once. An edge
        // back to an object still on the path is a cycle the unarchiver
        // resolves to the object in progress; it adds no depth.
        var height = [Int32](repeating: -1, count: count)      // -1 new, -2 on the path
        var stack: [(node: Int, kids: [Int], next: Int, best: Int32)] = [(top, try children(top), 0, 0)]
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
                    stack.append((child, try children(child), 0, 0))
                default:
                    stack[last].best = max(stack[last].best, height[child])
                }
            } else {
                let done = stack.removeLast()
                let h = done.best + 1
                guard h <= Int32(maxDepth) else { throw fail("nested deeper than \(maxDepth)") }
                height[done.node] = h
                if !stack.isEmpty { stack[stack.count - 1].best = max(stack[stack.count - 1].best, h) }
            }
        }
    }
}
