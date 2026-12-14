import Foundation

/// Reads a child process's pipe to its end on a thread of its own, handing
/// each chunk to `onChunk` in the order it was read, one call at a time and
/// always from that thread. `wait()` returns once the pipe has reached its end
/// and the last call has returned, so state the closure built is the caller's
/// to read from then on without a lock.
///
/// What it replaces is a `readabilityHandler` cleared after the exit and
/// followed by `readToEnd()`. Clearing the handler does not wait for a call
/// of it that is already running, so the remainder was handed over on the
/// caller's thread while the handler's last chunk was still being, and could
/// overtake it: two threads in one consumer, and a waveform extraction
/// aborted in its peak accumulator.
///
/// Start it after `Process.run()` has succeeded: until a child holds the
/// write end, and the parent has closed its own copy, the pipe has no end
/// to read up to. A child that never exits keeps it open, so stopping the
/// tool (terminate, or a watchdog) is what ends a drain early.
public final class PipeDrain: @unchecked Sendable {
    private let finished = DispatchSemaphore(value: 0)
    private let joinLock = NSLock()
    private var joined = false

    /// - Parameter qualityOfService: the reading thread's; by default the
    ///   caller's, since the consumer's work is the caller's work.
    public init(_ handle: FileHandle,
                qualityOfService: QualityOfService? = nil,
                onChunk: @escaping (Data) -> Void) {
        let finished = finished
        // A thread, not a dispatch queue: a drain blocks in read() for as
        // long as the tool runs, and several at once must not hold the
        // shared pool's threads.
        //
        // Each chunk read and handed over inside its own autorelease pool:
        // `availableData` returns an autoreleased buffer, and a thread's
        // outer pool drains only when the thread ends, so without one the
        // whole stream stayed in memory until EOF (3 GB held for 3 GB read;
        // a reel of discrete PCM is more).
        let thread = Thread {
            while autoreleasepool(invoking: { () -> Bool in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return false }
                onChunk(chunk)
                return true
            }) {}
            finished.signal()
        }
        thread.name = "PipeDrain"
        thread.qualityOfService = qualityOfService ?? Thread.current.qualityOfService
        thread.start()
    }

    /// Blocks until the pipe has reached its end and the last `onChunk` call
    /// has returned. Calling it again returns at once.
    public func wait() {
        joinLock.lock()
        defer { joinLock.unlock() }
        guard !joined else { return }
        finished.wait()
        joined = true
    }
}
