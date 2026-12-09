import Foundation
import os

// MARK: - What the picture pipeline did, once a second
//
// A player that shows nothing while its decoders run flat out leaves no trace
// of why: frames come back too late, or fail, or are thrown away by a seek, and
// all three look the same from the outside — the statistics panel says "0 fps,
// dropped". This keeps the few numbers that tell them apart and writes one
// line a second while playing:
//
//   log stream --level info --predicate 'subsystem == "com.alphasub.dcp"'
//
// It is cheap enough to leave on: a lock held for a few additions per frame,
// and nothing at all when not playing.

final class DCPPlaybackTrace: @unchecked Sendable {
    static let shared = DCPPlaybackTrace()

    private let log = Logger(subsystem: "com.alphasub.dcp", category: "playback")
    private let lock = NSLock()

    // Decode side, written by the decode tasks.
    private var decodes = 0
    private var failures = 0
    private var lastFailure = ""
    private var readMs = 0.0, readMax = 0.0
    private var gateMs = 0.0, gateMax = 0.0
    private var grokMs = 0.0, grokMax = 0.0
    private var convertMs = 0.0, convertMax = 0.0
    private var totalMs = 0.0, totalMax = 0.0

    // Display side, written on the display queue.
    private var ticks = 0
    private var clockMax = 0.0
    private var frameChanges = 0
    private var jumps = 0
    private var presented = 0
    private var late = 0
    private var failed = 0
    private var lagSum = 0
    private var lagCount = 0
    private var lastLog = DispatchTime.now().uptimeNanoseconds

    static func ms(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
    }

    func decoded(read: Double, gate: Double, grok: Double, convert: Double, total: Double) {
        lock.lock()
        decodes += 1
        readMs += read; readMax = max(readMax, read)
        gateMs += gate; gateMax = max(gateMax, gate)
        grokMs += grok; grokMax = max(grokMax, grok)
        convertMs += convert; convertMax = max(convertMax, convert)
        totalMs += total; totalMax = max(totalMax, total)
        lock.unlock()
    }

    func decodeFailed(_ error: Error) {
        guard !(error is CancellationError) else { return }
        lock.lock()
        failures += 1
        lastFailure = String(describing: error).prefix(160).description
        lock.unlock()
    }

    func tick(clockReadMs: Double) {
        lock.lock(); ticks += 1; clockMax = max(clockMax, clockReadMs); lock.unlock()
    }

    func frameChanged(jumped: Bool) {
        lock.lock(); frameChanges += 1; if jumped { jumps += 1 }; lock.unlock()
    }

    /// `lag`: how many frames the playhead had moved on when the frame came back.
    func presented(lag: Int) {
        lock.lock(); presented += 1; lagSum += lag; lagCount += 1; lock.unlock()
    }

    func late(lag: Int) {
        lock.lock(); late += 1; lagSum += lag; lagCount += 1; lock.unlock()
    }

    func fetchFailed() {
        lock.lock(); failed += 1; lock.unlock()
    }

    /// Called from the display loop on every tick; writes and resets once a
    /// second while playing, and only resets while parked.
    func flushIfDue(playing: Bool, clockTime: Double, frame: Int) {
        let now = DispatchTime.now().uptimeNanoseconds
        lock.lock()
        guard now &- lastLog >= 1_000_000_000 else { lock.unlock(); return }
        let seconds = Double(now &- lastLog) / 1e9
        lastLog = now
        let d = max(decodes, 1)
        let line = String(format:
            "t=%.2f f=%d %.1fs ticks=%d clock<=%.1fms changes=%d jumps=%d shown=%d late=%d failed=%d lag=%.1f | decodes=%d fail=%d read=%.0f/%.0f gate=%.0f/%.0f grok=%.0f/%.0f conv=%.0f/%.0f total=%.0f/%.0f ms",
            clockTime, frame, seconds, ticks, clockMax, frameChanges, jumps, presented, late, failed,
            lagCount > 0 ? Double(lagSum) / Double(lagCount) : 0,
            decodes, failures,
            readMs / Double(d), readMax, gateMs / Double(d), gateMax,
            grokMs / Double(d), grokMax, convertMs / Double(d), convertMax,
            totalMs / Double(d), totalMax)
        let failure = lastFailure
        decodes = 0; failures = 0; lastFailure = ""
        readMs = 0; readMax = 0; gateMs = 0; gateMax = 0
        grokMs = 0; grokMax = 0; convertMs = 0; convertMax = 0; totalMs = 0; totalMax = 0
        ticks = 0; clockMax = 0; frameChanges = 0; jumps = 0
        presented = 0; late = 0; failed = 0; lagSum = 0; lagCount = 0
        lock.unlock()
        guard playing else { return }
        log.info("\(line, privacy: .public)")
        if !failure.isEmpty { log.info("last decode failure: \(failure, privacy: .public)") }
    }
}
