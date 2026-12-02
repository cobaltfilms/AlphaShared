import XCTest
@testable import AlphaSubDCPPlayback

/// The decode gate caps concurrent Grok decodes at 2–4 slots, and seeking
/// cancels decodes constantly — so a slot that leaks on a cancellation path
/// is fatal: after a handful of leaks every decode blocks forever and the
/// picture freezes for the rest of the session. These tests pin the two
/// cancellation paths that can leak.
final class DecodeGateTests: XCTestCase {

    /// A task cancelled BEFORE it reaches the gate must not take a slot: its
    /// next `checkCancellation()` throws, and the matching `release()` would
    /// never run.
    func testAlreadyCancelledTaskTakesNoSlot() async throws {
        let gate = DecodeGate(limit: 2)
        let task = Task<Bool, Never> {
            while !Task.isCancelled { await Task.yield() }
            return await gate.acquire()
        }
        task.cancel()
        let granted = await task.value

        XCTAssertFalse(granted, "a cancelled task must be told it holds nothing")
        let active = await gate.activeSlots
        XCTAssertEqual(active, 0, "the gate leaked a slot to a cancelled task")
    }

    /// A task cancelled while WAITING resumes without a slot, and the slots
    /// held by the running tasks all come back once they release.
    func testCancelledWaiterLeavesGateBalanced() async throws {
        let gate = DecodeGate(limit: 1)
        let held = await gate.acquire()
        XCTAssertTrue(held)

        let waiter = Task<Bool, Never> { await gate.acquire() }
        // Give the waiter time to park on the continuation, then cancel it.
        try await Task.sleep(nanoseconds: 50_000_000)
        waiter.cancel()
        let grantedToWaiter = await waiter.value
        XCTAssertFalse(grantedToWaiter, "a cancelled waiter must not hold a slot")

        await gate.release()   // the one real holder
        let active = await gate.activeSlots
        XCTAssertEqual(active, 0, "the gate did not drain after a cancelled waiter")

        // And the gate is still usable at full capacity afterwards.
        let again = await gate.acquire()
        XCTAssertTrue(again, "the gate lost capacity across a cancellation")
        await gate.release()
    }

    /// Repeated cancel/acquire cycles — the shape a scrub produces — must not
    /// erode capacity.
    func testCapacitySurvivesRepeatedCancellation() async throws {
        let gate = DecodeGate(limit: 2)
        for _ in 0..<20 {
            let task = Task<Bool, Never> {
                while !Task.isCancelled { await Task.yield() }
                return await gate.acquire()
            }
            task.cancel()
            if await task.value { await gate.release() }
        }
        // Both slots must still be grantable.
        let a = await gate.acquire()
        let b = await gate.acquire()
        XCTAssertTrue(a && b, "the gate lost slots over repeated cancellations")
        await gate.release()
        await gate.release()
        let active = await gate.activeSlots
        XCTAssertEqual(active, 0)
    }
}
