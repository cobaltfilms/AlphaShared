import XCTest
import AlphaSubCore
@testable import AlphaSubDCPRead
@testable import AlphaSubDCPWrite

/// `DCPMediaExtractor.runStreaming` hands a tool's stdout to its caller while
/// the tool runs: the waveform and audio extraction build their buffers from
/// it, the proxies read their progress from it. Those callers keep plain
/// state in the closure, so every byte has to arrive exactly once, in order,
/// and from one thread at a time.
///
/// It did not. stdout was read by a `readabilityHandler`, and after the exit
/// the handler was cleared and the rest read with `readToEnd()` on the
/// calling thread. Clearing a handler does not wait for a call of it that is
/// already running, so the remainder was delivered while the last chunk was
/// still being, by a second thread, and could overtake it. Two threads
/// appending to one buffer is how a waveform extraction aborted in
/// `MultiChannelPeakAccumulator.append`.
///
/// The child here is `cat` of a file well over any pipe buffer, and the
/// consumer is slow, as a real one is: at the exit the pipe is full and the
/// handler busy, which is exactly the moment of the race.
///
/// `RoutedSourcePrep`'s conversion read ffmpeg's stderr the same way and is
/// checked at the end.
final class StreamedToolOutputTests: XCTestCase {

    private var scratch: URL!
    private var payload: URL!
    private var expected = Data()

    override func setUpWithError() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("streamed-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        // 1 MiB that is not periodic, so a chunk delivered twice, dropped or
        // out of place cannot compare equal by accident.
        var generator = SplitMix64(seed: 0x5EED)
        var bytes = [UInt8](repeating: 0, count: 1 << 20)
        for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: generator.next()) }
        expected = Data(bytes)
        payload = scratch.appendingPathComponent("payload.bin")
        try expected.write(to: payload)
    }

    override func tearDownWithError() throws {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// Records what reached `onStdout`, and whether it was ever entered
    /// while another call of it was still running.
    private final class Consumer: @unchecked Sendable {
        private let inside = NSLock()
        private let tally = NSLock()
        private var _received = Data()
        private var _overlaps = 0
        let delay: useconds_t

        init(delay: useconds_t) { self.delay = delay }

        /// The bytes are kept in the order the calls reached this point even
        /// when two overlap, so a corrupted result is the delivery's fault,
        /// not this recorder's.
        func deliver(_ chunk: Data) {
            tally.lock(); _received.append(chunk); tally.unlock()
            guard inside.try() else {
                tally.lock(); _overlaps += 1; tally.unlock()
                return
            }
            if delay > 0 { usleep(delay) }
            inside.unlock()
        }

        var received: Data { tally.lock(); defer { tally.unlock() }; return _received }
        var overlaps: Int { tally.lock(); defer { tally.unlock() }; return _overlaps }
    }

    /// Runs `work` off the test's thread and fails, rather than hanging the
    /// suite, if it has not returned in `seconds`.
    private func returns<T>(within seconds: TimeInterval,
                            _ work: @escaping () throws -> T) -> Result<T, Error>? {
        let done = expectation(description: "runStreaming returned")
        var outcome: Result<T, Error>?
        DispatchQueue.global().async {
            outcome = Result { try work() }
            done.fulfill()
        }
        wait(for: [done], timeout: seconds)
        return outcome
    }

    func testEveryByteArrivesOnceInOrderAndNeverConcurrently() throws {
        let iterations = 40
        var overlapping = 0, corrupted = 0
        for _ in 0..<iterations {
            let consumer = Consumer(delay: 300)
            let extractor = DCPMediaExtractor()
            let outcome = returns(within: 30) {
                try extractor.runStreaming(ffmpeg: "/bin/cat", args: [self.payload.path],
                                           onStdout: consumer.deliver)
            }
            try XCTUnwrap(outcome, "runStreaming did not return").get()
            if consumer.overlaps > 0 { overlapping += 1 }
            if consumer.received != expected { corrupted += 1 }
        }
        XCTAssertEqual(overlapping, 0,
                       "onStdout was entered by two threads at once in \(overlapping)/\(iterations) runs")
        XCTAssertEqual(corrupted, 0,
                       "stdout arrived incomplete, duplicated or out of order in \(corrupted)/\(iterations) runs")
    }

    /// What the real callers do: plain local state in the closure, no lock,
    /// read after `runStreaming` returns. That is only sound if every call
    /// has finished, on one thread at a time, before it returns. Thread
    /// Sanitizer names the race here; run off the main thread, as the
    /// extraction is in the apps.
    func testACallerWithPlainStateSeesEverything() throws {
        let expectedHash = expected.reduce(UInt64(0)) { $0 &* 31 &+ UInt64($1) }
        var wrong = 0
        for _ in 0..<40 {
            let outcome = returns(within: 30) { () throws -> Bool in
                var count = 0
                var hash: UInt64 = 0
                let extractor = DCPMediaExtractor()
                try extractor.runStreaming(ffmpeg: "/bin/cat", args: [self.payload.path]) { chunk in
                    // A consumer slower than the tool, as a waveform is beside
                    // ffmpeg, so the pipe is full when the tool exits. State
                    // is then updated all through the call, as a peak
                    // accumulator's is; the hash depends on every byte's place.
                    usleep(300)
                    for byte in chunk {
                        hash = hash &* 31 &+ UInt64(byte)
                        count += 1
                    }
                }
                return count == self.expected.count && hash == expectedHash
            }
            if try XCTUnwrap(outcome, "runStreaming did not return").get() == false { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0, "lost, repeated or reordered stdout in \(wrong)/40 runs")
    }

    /// A fast consumer as well: the tail must not be lost when the handler
    /// is idle at the exit either.
    func testAFastConsumerGetsTheTailToo() throws {
        for _ in 0..<40 {
            let consumer = Consumer(delay: 0)
            let extractor = DCPMediaExtractor()
            let outcome = returns(within: 30) {
                try extractor.runStreaming(ffmpeg: "/bin/cat", args: [self.payload.path],
                                           onStdout: consumer.deliver)
            }
            try XCTUnwrap(outcome, "runStreaming did not return").get()
            XCTAssertEqual(consumer.overlaps, 0)
            XCTAssertEqual(consumer.received.count, expected.count)
            XCTAssertEqual(consumer.received, expected)
        }
    }

    /// Both pipes past their buffer, stderr first: neither may stop the
    /// tool, and the error still carries the end of what it said.
    func testBothPipesFullAndAFailureStillReportsTheLastLines() throws {
        let script = """
            i=0
            while [ $i -lt 4096 ]; do
              echo "diagnostic line $i ................................................................" >&2
              i=$((i+1))
            done
            cat "$0"
            echo "the last thing it said" >&2
            exit 3
            """
        let consumer = Consumer(delay: 50)
        let extractor = DCPMediaExtractor()
        let outcome = returns(within: 30) {
            try extractor.runStreaming(ffmpeg: "/bin/sh", args: ["-c", script, self.payload.path],
                                       onStdout: consumer.deliver)
        }
        XCTAssertThrowsError(try XCTUnwrap(outcome, "runStreaming blocked on a full pipe").get()) {
            guard case DCPMediaExtractor.ExtractError.failed(let tail) = $0 else {
                return XCTFail("expected failed(_:), got \($0)")
            }
            XCTAssertTrue(tail.contains("the last thing it said"), tail)
        }
        XCTAssertEqual(consumer.overlaps, 0)
        XCTAssertEqual(consumer.received, expected)
    }

    /// Cancelling still ends the tool and throws `cancelled`, promptly.
    func testCancelStopsAToolThatNeverEnds() throws {
        let extractor = DCPMediaExtractor()
        let flowing = DispatchSemaphore(value: 0)
        let signalled = NSLock()
        var once = false
        let ended = expectation(description: "runStreaming returned")
        var outcome: Result<Void, Error>?
        DispatchQueue.global().async {
            outcome = Result {
                try extractor.runStreaming(ffmpeg: "/bin/cat", args: ["/dev/zero"]) { _ in
                    signalled.lock(); defer { signalled.unlock() }
                    if !once { once = true; flowing.signal() }
                }
            }
            ended.fulfill()
        }
        XCTAssertEqual(flowing.wait(timeout: .now() + 20), .success, "no output from the tool")
        extractor.cancel()
        wait(for: [ended], timeout: 20)
        XCTAssertThrowsError(try XCTUnwrap(outcome, "cancel did not end the tool").get()) {
            guard case DCPMediaExtractor.ExtractError.cancelled = $0 else {
                return XCTFail("expected cancelled, got \($0)")
            }
        }
    }

    /// A cancel that arrives while the tool is being launched. `cancel()`
    /// terminated only a process already running, and nothing looked again
    /// after the launch, so a cancel landing in that window was lost: the
    /// tool ran to its end and only then was `cancelled` thrown. Cancels
    /// here come from another thread 0 to 2 ms after the call, which walks
    /// across the launch. The tool counts in shell builtins (no child that
    /// could outlive it on the pipes) and leaves a marker if it gets to the
    /// end, so what is checked is the outcome, not a time.
    func testACancelDuringTheLaunchIsNeverLost() throws {
        let marker = scratch.appendingPathComponent("ran-to-the-end")
        let script = """
            i=0
            while [ $i -lt 300000 ]; do i=$((i+1)); done
            echo done > "$0"
            """
        var completed = 0
        for i in 0..<40 {
            try? FileManager.default.removeItem(at: marker)
            let extractor = DCPMediaExtractor()
            let go = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                go.wait()
                usleep(useconds_t(i * 50))
                extractor.cancel()
            }
            let outcome = returns(within: 60) { () throws -> Void in
                go.signal()
                try extractor.runStreaming(ffmpeg: "/bin/sh", args: ["-c", script, marker.path]) { _ in }
            }
            XCTAssertThrowsError(try XCTUnwrap(outcome, "runStreaming did not return").get()) {
                guard case DCPMediaExtractor.ExtractError.cancelled = $0 else {
                    return XCTFail("expected cancelled, got \($0)")
                }
            }
            if FileManager.default.fileExists(atPath: marker.path) { completed += 1 }
            XCTAssertFalse(extractor.running.holdsProcess)
        }
        XCTAssertEqual(completed, 0, "the cancel was lost and the tool ran to its end in \(completed)/40 runs")
    }

    /// The finished tool is let go of whatever the ending — success, failure
    /// or cancel — so its pipes and arguments do not live as long as the
    /// extractor.
    func testTheToolIsReleasedOnceItHasExited() throws {
        let succeeded = DCPMediaExtractor()
        try succeeded.runStreaming(ffmpeg: "/bin/cat", args: [payload.path]) { _ in }
        XCTAssertFalse(succeeded.running.holdsProcess, "kept after success")

        let failed = DCPMediaExtractor()
        XCTAssertThrowsError(try failed.runStreaming(ffmpeg: "/bin/sh", args: ["-c", "exit 3"]) { _ in })
        XCTAssertFalse(failed.running.holdsProcess, "kept after a failure")

        let cancelled = DCPMediaExtractor()
        XCTAssertThrowsError(try cancelled.runStreaming(ffmpeg: "/bin/cat", args: ["/dev/zero"]) { _ in
            cancelled.cancel()
        })
        XCTAssertFalse(cancelled.running.holdsProcess, "kept after a cancel")
    }

    // MARK: - Sound decryption (asdcp-unwrap)

    /// A fake asdcp-unwrap that writes part of the plaintext to its last
    /// argument, then does `rest`.
    private func unwrapTool(_ rest: String) throws -> String {
        let tool = scratch.appendingPathComponent("asdcp-unwrap-\(UUID().uuidString)")
        try """
            #!/bin/sh
            for last; do :; done
            printf 'RIFF partial plaintext' > "$last"
            \(rest)
            """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        return tool.path
    }

    private func decryptedLeftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? [])
            .filter { $0.hasPrefix("decrypt-") }
    }

    func testAFailedOrCancelledDecryptLeavesNoPlaintext() throws {
        let key = Data(repeating: 0x42, count: 16)
        let mxf = payload.path

        let failing = DCPMediaExtractor()
        failing.asdcpUnwrapOverride = try unwrapTool("echo 'bad key' >&2; exit 1")
        XCTAssertThrowsError(try failing.decryptSoundMXF(
            at: mxf, key: key, to: scratch.appendingPathComponent("decrypt-a.wav")))
        XCTAssertEqual(decryptedLeftovers(), [], "a failed decrypt left plaintext behind")
        XCTAssertFalse(failing.running.holdsProcess)

        let stopped = DCPMediaExtractor()
        stopped.asdcpUnwrapOverride = try unwrapTool("exec sleep 30")
        let output = scratch.appendingPathComponent("decrypt-b.wav")
        DispatchQueue.global().async {
            // Once the tool has started writing.
            while !FileManager.default.fileExists(atPath: output.path) { usleep(1000) }
            stopped.cancel()
        }
        let outcome = returns(within: 20) { try stopped.decryptSoundMXF(at: mxf, key: key, to: output) }
        XCTAssertThrowsError(try XCTUnwrap(outcome, "the cancel did not stop asdcp-unwrap").get()) {
            guard case DCPMediaExtractor.ExtractError.cancelled = $0 else {
                return XCTFail("expected cancelled, got \($0)")
            }
        }
        XCTAssertEqual(decryptedLeftovers(), [], "a cancelled decrypt left plaintext behind")
        XCTAssertFalse(stopped.running.holdsProcess)

        let working = DCPMediaExtractor()
        working.asdcpUnwrapOverride = try unwrapTool("exit 0")
        try working.decryptSoundMXF(at: mxf, key: key, to: scratch.appendingPathComponent("decrypt-c.wav"))
        XCTAssertEqual(decryptedLeftovers(), ["decrypt-c.wav"], "a successful decrypt is the caller's to remove")
        XCTAssertFalse(working.running.holdsProcess)
    }

    /// A process that died mid-decrypt leaves its file; the cache sweep at
    /// the next launch is what removes it, and its pattern has to match.
    func testTheCacheSweepTakesADecryptLeftByACrash() throws {
        let root = scratch.appendingPathComponent("cache", isDirectory: true)
        let folder = root.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let leftover = folder.appendingPathComponent("decrypt-\(UUID().uuidString.lowercased()).wav")
        try Data("RIFF partial plaintext".utf8).write(to: leftover)
        DCPMediaExtractor.sweepCache(now: Date().addingTimeInterval(2 * 86_400), root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
    }

    /// Plaintext whose writer is gone is removed at once, in the folder of
    /// the composition just played too; a running pass's file stays. The
    /// writer is told by the process id in the name, and a reused id by a
    /// process that started after the file was made.
    func testTheCacheSweepTakesAtOnceADecryptWhoseWriterIsGone() throws {
        let root = scratch.appendingPathComponent("cache", isDirectory: true)
        let composition = DCPComposition(standard: .smpte, title: "played", reels: [])
        let folder = root.appendingPathComponent(composition.uuid.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sound = DCPAssetRef(kind: .sound, editRateNum: 24, intrinsicDuration: 24, duration: 24)

        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        let dead = folder.appendingPathComponent(
            DCPMediaExtractor.decryptScratchName(for: sound, pid: ended.processIdentifier))
        let running = folder.appendingPathComponent(DCPMediaExtractor.decryptScratchName(for: sound))
        let reused = folder.appendingPathComponent(DCPMediaExtractor.decryptScratchName(for: sound))
        for file in [dead, running, reused] { try Data("RIFF plaintext".utf8).write(to: file) }
        // Made before this process started: whoever wrote it had this id first.
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -30 * 86_400)],
                                              ofItemAtPath: reused.path)

        DCPMediaExtractor.sweepCache(keeping: composition, root: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dead.path), "a dead writer's plaintext was kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: reused.path), "a reused process id kept plaintext")
        XCTAssertTrue(FileManager.default.fileExists(atPath: running.path), "a running pass lost its file")
    }

    // MARK: - RoutedSourcePrep (ffmpeg conversion, stderr only)

    /// A 44.1 kHz source has to be converted; the fake ffmpeg says far more
    /// than a pipe holds and fails. The error must carry its very last line:
    /// with the old handler, whatever it had not read when it was cleared
    /// was dropped, and the log was read while it could still be appending.
    func testAFailedConversionReportsTheLastLineOfALongLog() throws {
        let wav = scratch.appendingPathComponent("44k.wav")
        var header = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { header.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { header.append(contentsOf: $0) } }
        let frames = 4410
        header.append(contentsOf: Array("RIFF".utf8)); u32(36 + frames * 2)
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8)); u32(16)
        u16(1); u16(1); u32(44_100); u32(44_100 * 2); u16(2); u16(16)
        header.append(contentsOf: Array("data".utf8)); u32(frames * 2)
        try (header + Data(count: frames * 2)).write(to: wav)

        let tool = scratch.appendingPathComponent("ffmpeg")
        try """
            #!/bin/sh
            i=0
            while [ $i -lt 4096 ]; do
              echo "size=  $i kB time=00:00:00.00 bitrate= ... speed= ......................................" >&2
              i=$((i+1))
            done
            echo "the last thing it said" >&2
            exit 1
            """.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        RoutedSourcePrep.ffmpegOverride = tool.path
        defer { RoutedSourcePrep.ffmpegOverride = nil }

        for _ in 0..<10 {
            let outcome = returns(within: 30) {
                try RoutedSourcePrep.prepare(sources: [wav.path], scratch: self.scratch)
            }
            XCTAssertThrowsError(try XCTUnwrap(outcome, "the conversion blocked on a full pipe").get()) {
                guard case RoutedSourcePrep.PrepError.conversionFailed(_, let line) = $0 else {
                    return XCTFail("expected conversionFailed, got \($0)")
                }
                XCTAssertEqual(line, "the last thing it said")
            }
        }
    }
}

/// A small deterministic generator, so the payload is the same on every run.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
