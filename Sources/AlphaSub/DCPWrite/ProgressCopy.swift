import Foundation
import Darwin

/// Copies one file and says how far it has got.
///
/// "Copy MXF" used to ship the track files with `FileManager.copyItem`, which
/// says nothing until it returns. On one volume that is an APFS clone and
/// returns at once; from a network share to anywhere else it is a feature's
/// worth of picture, minutes to hours, and the export's row sat at nothing the
/// whole time — reported as "the export does nothing" (2026-12-08).
///
/// `copyfile(3)` with `COPYFILE_CLONE` keeps the clone where the volume can
/// make one, and calls back every chunk otherwise, which is where the
/// progress and the cancel come from.
enum ProgressCopy {

    enum Failure: LocalizedError {
        case copyFailed(String, Int32)

        var errorDescription: String? {
            switch self {
            case .copyFailed(let name, let code):
                return String(localized: "Could not copy \(name): \(String(cString: strerror(code))).")
            }
        }
    }

    /// The callback's context. A class so the C callback can reach it
    /// through one pointer.
    private final class Context {
        let total: Int64
        let progress: (Double) -> Void
        let isCancelled: () -> Bool
        var lastReport = Date.distantPast
        init(total: Int64, progress: @escaping (Double) -> Void, isCancelled: @escaping () -> Bool) {
            self.total = total
            self.progress = progress
            self.isCancelled = isCancelled
        }
    }

    /// Copies `source` to `destination`, which must not exist. `progress`
    /// gets 0…1, at most ten times a second. Throws `CancellationError` when
    /// `isCancelled` answers true, leaving no partial file behind.
    static func copy(_ source: URL, to destination: URL,
                     progress: @escaping (Double) -> Void,
                     isCancelled: @escaping () -> Bool) throws {
        if isCancelled() { throw CancellationError() }
        let total = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let context = Context(total: total, progress: progress, isCancelled: isCancelled)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }

        let callback: copyfile_callback_t = { what, stage, state, _, _, ctx in
            guard let ctx else { return COPYFILE_CONTINUE }
            let context = Unmanaged<Context>.fromOpaque(ctx).takeUnretainedValue()
            if context.isCancelled() { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS, context.total > 0 {
                let now = Date()
                if now.timeIntervalSince(context.lastReport) >= 0.1 {
                    context.lastReport = now
                    var copied: off_t = 0
                    if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) == 0 {
                        context.progress(min(1, Double(copied) / Double(context.total)))
                    }
                }
            }
            return COPYFILE_CONTINUE
        }
        let unmanaged = Unmanaged.passRetained(context)
        defer { unmanaged.release() }
        // The option takes the function pointer itself, not a pointer to it.
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), unmanaged.toOpaque())

        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)
        let status = copyfile(source.path, destination.path, state, flags)
        if status != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: destination)
            if isCancelled() { throw CancellationError() }
            throw Failure.copyFailed(source.lastPathComponent, code)
        }
        progress(1)
    }
}
