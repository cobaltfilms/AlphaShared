import XCTest
import Darwin
@testable import AlphaSubCore

/// `PipeDrain` carries whole reels of PCM: a two-hour stereo extraction is
/// about 1.4 GB through one drain, sixteen discrete channels about 11 GB. It
/// has to hand that over without keeping it. Each `availableData` chunk is
/// autoreleased, and a thread's own pool drains only when the thread ends, so
/// a read loop without a pool of its own held every byte read until EOF.
final class PipeDrainTests: XCTestCase {

    /// The process's footprint as Activity Monitor counts it, or nil when
    /// the kernel will not say.
    private func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : nil
    }

    func testAGigabyteThroughADrainIsNotKept() throws {
        guard let before = footprint() else {
            throw XCTSkip("task_info(TASK_VM_INFO) is not available here")
        }
        let total = 1 << 30
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/dd")
        proc.arguments = ["if=/dev/zero", "bs=1048576", "count=\(total >> 20)"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        // Sampled while the stream flows: the old loop let go of everything
        // only once its thread had ended, after the last chunk.
        var received = 0
        var peak = before
        var chunks = 0
        var measured = true
        let drain = PipeDrain(out.fileHandleForReading) { chunk in
            received += chunk.count
            chunks += 1
            if chunks % 64 == 0 {
                if let now = self.footprint() { peak = max(peak, now) } else { measured = false }
            }
        }
        proc.waitUntilExit()
        drain.wait()
        if let now = footprint() { peak = max(peak, now) } else { measured = false }

        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertEqual(received, total)
        guard measured else { throw XCTSkip("task_info failed during the stream") }
        let grownMB = Double(peak > before ? peak - before : 0) / 1_048_576
        // A drain that keeps what it reads grows by the whole stream, about
        // 1030 MB here; one that does not, by about 1 MB, 5 under Thread
        // Sanitizer and 360 under Address Sanitizer, whose own bookkeeping
        // grows with every allocation. The bound sits between the two.
        XCTAssertLessThan(grownMB, 512,
                          "the drain held \(Int(grownMB)) MB while 1024 MB went through it")
    }

    func testChunksArriveInOrderOnOneThreadAndAllBeforeWaitReturns() throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "i=0; while [ $i -lt 20000 ]; do echo $i; i=$((i+1)); done"]
        let out = Pipe()
        proc.standardOutput = out
        try proc.run()
        var text = Data()
        var threads = Set<String>()
        let drain = PipeDrain(out.fileHandleForReading) { chunk in
            text.append(chunk)
            threads.insert("\(Unmanaged.passUnretained(Thread.current).toOpaque())")
        }
        proc.waitUntilExit()
        drain.wait()
        drain.wait() // a second wait returns at once
        let lines = String(decoding: text, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 20000)
        XCTAssertTrue(lines.enumerated().allSatisfy { $0.element == Substring(String($0.offset)) })
        XCTAssertEqual(threads.count, 1)
    }
}
