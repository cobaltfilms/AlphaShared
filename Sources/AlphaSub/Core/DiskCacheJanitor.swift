import Foundation

// MARK: - Caches that are allowed to end
//
// The apps keep media they can always make again: a WAV read out of a DCP's
// sound, a preview of a linked sound source. Each is feature-sized, and each
// was kept for ever. Nothing removed the cache of a composition that was
// deleted, closed or merely duplicated, and on 2026-12-08 one Mac carried
// 15 GB of sound previews and 8.4 GB of extracted DCP sound from projects
// long gone, while the office Macs ran out of SSD.
//
// The rule now: an entry that has not been used for `maxAge` goes, and the
// cache as a whole stays under `maxBytes`, least recently used first. "Used"
// is the entry's modification date, which `markUsed` moves forward each time
// a cached file is handed out, so a file that is played every day never ages
// out however old it is. Everything here can be rebuilt: removing it costs
// the next play a wait, never a project.

public enum DiskCacheJanitor {

    public struct Policy: Sendable, Equatable {
        /// An entry unused for longer than this is removed.
        public var maxAge: TimeInterval
        /// The cache is trimmed to this, least recently used first.
        public var maxBytes: Int64
        /// An entry used more recently than this is never trimmed for size:
        /// it may be playing right now, in this app or the other one.
        public var recentGrace: TimeInterval

        public init(maxAge: TimeInterval, maxBytes: Int64, recentGrace: TimeInterval = 3_600) {
            self.maxAge = maxAge
            self.maxBytes = maxBytes
            self.recentGrace = recentGrace
        }

        /// Two weeks, 15 GB: room for the sound of a couple of features with
        /// all their channels, and nothing older than a fortnight.
        public static let mediaDefault = Policy(maxAge: 14 * 86_400, maxBytes: 15 * 1_000_000_000)
    }

    public struct Result: Sendable, Equatable {
        public var removedEntries = 0
        public var freedBytes: Int64 = 0
        public init() {}
    }

    /// Record that `url` was just used, so it is the last thing trimmed.
    public static func markUsed(_ url: URL, now: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: url.path)
    }

    /// Apply `policy` to the entries directly inside `root` (files or
    /// folders; a folder is one entry, last used when its newest file was).
    /// `keep` names entries that must stay whatever their age.
    @discardableResult
    public static func sweep(_ root: URL, policy: Policy, now: Date = Date(),
                             keep: (URL) -> Bool = { _ in false }) -> Result {
        var result = Result()
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]) else {
            return result
        }
        var entries: [(url: URL, used: Date, bytes: Int64)] = []
        for child in children where !keep(child) {
            let (used, bytes) = usage(of: child)
            entries.append((child, used, bytes))
        }

        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        var survivors: [(url: URL, used: Date, bytes: Int64)] = []
        for entry in entries {
            if now.timeIntervalSince(entry.used) > policy.maxAge, remove(entry.url) {
                result.removedEntries += 1
                result.freedBytes += entry.bytes
                total -= entry.bytes
            } else {
                survivors.append(entry)
            }
        }
        // Kept entries still take room: count them, never remove them.
        for child in children where keep(child) { total += usage(of: child).bytes }

        for entry in survivors.sorted(by: { $0.used < $1.used }) where total > policy.maxBytes {
            guard now.timeIntervalSince(entry.used) > policy.recentGrace else { break }
            if remove(entry.url) {
                result.removedEntries += 1
                result.freedBytes += entry.bytes
                total -= entry.bytes
            }
        }
        return result
    }

    /// Remove the entries of `directory` whose names match `matches` and
    /// that have not changed for `olderThan`: scratch a crashed or killed
    /// job left behind. The age keeps a job still running in another copy
    /// of an app (both apps share the temp folder) out of reach.
    @discardableResult
    public static func removeLeftovers(in directory: URL, olderThan age: TimeInterval,
                                       now: Date = Date(),
                                       matching matches: (String) -> Bool) -> Result {
        var result = Result()
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return result }
        for child in children where matches(child.lastPathComponent) {
            let (used, bytes) = usage(of: child)
            guard now.timeIntervalSince(used) > age, remove(child) else { continue }
            result.removedEntries += 1
            result.freedBytes += bytes
        }
        return result
    }

    /// What this package's code leaves in the temp folder when the job that
    /// made it never finishes, or finishes without looking back:
    /// - `AlphaSubUpdate-*`: the downloaded update and its unzipped app
    ///   (~170 MB), which a successful install never removed;
    /// - `alphasub-stagea-*`: the burn-in's intermediate movie, feature-sized,
    ///   left by a crash;
    /// - `alphasub-dcpwrite-*`, `alphasub-update-*`: package writer and updater
    ///   scratch a crash left;
    /// - `kdm-recipient-*`: certificates written to read them, never removed.
    /// Each must be old enough that no job running now can own it: the two
    /// apps share this folder.
    @discardableResult
    public static func sweepTemporaryLeftovers(in temporary: URL = FileManager.default.temporaryDirectory,
                                               now: Date = Date()) -> Result {
        let updates = removeLeftovers(in: temporary, olderThan: 3_600, now: now) {
            $0.hasPrefix("AlphaSubUpdate-")
        }
        let scratch = removeLeftovers(in: temporary, olderThan: 86_400, now: now) { name in
            ["alphasub-stagea-", "alphasub-dcpwrite-", "alphasub-update-", "kdm-recipient-"]
                .contains { name.hasPrefix($0) }
        }
        var result = Result()
        result.removedEntries = updates.removedEntries + scratch.removedEntries
        result.freedBytes = updates.freedBytes + scratch.freedBytes
        return result
    }

    /// Last use (the newest modification date in the entry) and size on disk.
    static func usage(of url: URL) -> (used: Date, bytes: Int64) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .totalFileAllocatedSizeKey, .isDirectoryKey]
        let values = try? url.resourceValues(forKeys: keys)
        var used = values?.contentModificationDate ?? .distantPast
        guard values?.isDirectory == true else {
            return (used, Int64(values?.totalFileAllocatedSize ?? 0))
        }
        var bytes: Int64 = 0
        if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) {
            for case let file as URL in walker {
                let v = try? file.resourceValues(forKeys: keys)
                bytes += Int64(v?.totalFileAllocatedSize ?? 0)
                if let date = v?.contentModificationDate, date > used { used = date }
            }
        }
        return (used, bytes)
    }

    private static func remove(_ url: URL) -> Bool {
        (try? FileManager.default.removeItem(at: url)) != nil
    }
}
