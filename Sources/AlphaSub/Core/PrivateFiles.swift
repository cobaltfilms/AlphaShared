import Foundation
import Darwin

/// Folders and files only their owner may read: the DCP signer's private
/// keys, the content-key store, decrypted sound.
///
/// They used to be written with the default umask — `DCPSigner/` 0755,
/// `leaf.key` and every `.dcpdig` 0644 — so any other account on the Mac
/// could copy the keys that sign every package and unlock every encrypted
/// one (security review 2026-12-01, M4 / DCP-M2). New folders are created
/// 0700 and new files 0600; folders that already exist are repaired the
/// first time the app uses them.
public enum PrivateFiles {

    /// Creates `directory` (and any missing parents) and makes it 0700.
    /// Parents keep the default mode: only the leaf holds secrets.
    public static func ensureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        _ = strip(directory.path)
    }

    /// Removes every group and other permission from `directory` and from
    /// everything beneath it, without following symbolic links. Owner bits
    /// are kept, so an executable stays executable for its owner.
    ///
    /// Returns the number of items whose mode changed.
    @discardableResult
    public static func repair(_ directory: URL) -> Int {
        var changed = strip(directory.path) ? 1 : 0
        guard let walker = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [])
        else { return changed }
        for case let url as URL in walker where strip(url.path) { changed += 1 }
        return changed
    }

    private static let lock = NSLock()
    private static var repaired = Set<String>()

    /// `repair(_:)` once per folder per process: the cheap way to call it
    /// from an accessor that runs often.
    public static func repairOnce(_ directory: URL) {
        let key = directory.standardizedFileURL.path
        lock.lock()
        let first = repaired.insert(key).inserted
        lock.unlock()
        if first, FileManager.default.fileExists(atPath: key) { repair(directory) }
    }

    /// Writes `data` to `url` as a 0600 file that is never readable by others,
    /// not even for an instant: the bytes go into a new file created 0600
    /// (`O_EXCL`, `O_NOFOLLOW`) beside the destination, which is then renamed
    /// over it. A symbolic link at `url` is replaced, never followed.
    public static func write(_ data: Data, to url: URL) throws {
        let temp = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var failure: Error?
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    return
                }
                offset += n
            }
        }
        if failure == nil, fchmod(fd, 0o600) != 0 {
            failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        close(fd)
        if failure == nil, rename(temp.path, url.path) != 0 {
            failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let failure {
            unlink(temp.path)
            throw failure
        }
    }

    /// Makes an existing file 0600 (or whatever it is, minus group/other).
    public static func restrict(_ url: URL) {
        _ = strip(url.path)
    }

    /// Clears group/other bits on `path` itself (never a link's target).
    private static func strip(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) != S_IFLNK else { return false }
        let mode = info.st_mode & 0o7777
        let wanted = mode & ~mode_t(0o077)
        guard wanted != mode else { return false }
        return chmod(path, wanted) == 0
    }
}
