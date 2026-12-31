import XCTest
import Combine
import AlphaSubCore
import AlphaSubDCPRead
import AlphaSubRender
@testable import AlphaSubVideoExport

/// Two things the Export Video queue did, seen on screen in AlphaDCP 1.6.17
/// on 2026-12-31.
///
/// Export… pressed after an Add to Queue added its job to the held queue
/// and left it held: both jobs waited and nothing rendered, under a hint
/// that reads "Use Export… to render now". And the queue's header kept its
/// Pause button over a queue whose last job had ended, because nothing was
/// published when the queue stopped.
@MainActor
final class ExportQueueStartTests: XCTestCase {

    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-queue-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    /// A video file that is not there. Its job is queued all the same — a
    /// source is opened when the job runs — and fails as soon as it does:
    /// enough to see which job a queue takes, and when.
    private func missingVideo() -> VideoExportInput {
        VideoExportInput(mediaURL: scratch.appendingPathComponent("no-such-source-\(UUID().uuidString).mov"))
    }

    /// A composition whose sound has not been read: `enqueue` reads how wide
    /// it is first and adds the job after. Its picture is not on disk and it
    /// has no sound file, so the reading is short and its job, a master, is
    /// refused as soon as it runs.
    private func unreadDCP() -> VideoExportInput {
        var composition = DCPComposition(standard: .smpte, title: "Not read yet",
                                         editRateNum: 24, editRateDen: 1)
        composition.reels = [DCPReel(picture: DCPAssetRef(
            kind: .picture, editRateNum: 24, intrinsicDuration: 24, duration: 24,
            filePath: "/nonexistent/picture-\(UUID().uuidString).mxf"))]
        return VideoExportInput(dcpComposition: composition)
    }

    private func output(_ name: String) -> URL {
        scratch.appendingPathComponent("\(name)-\(UUID().uuidString).mov")
    }

    /// Waits for the queue to hold `count` jobs.
    private func queued(_ count: Int, in model: VideoExportModel,
                        file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(30)
        while model.jobs.count < count {
            guard Date() < deadline else {
                return XCTFail("the job was never queued", file: file, line: line)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Waits for the queue to have nothing running and nothing waiting.
    private func drained(_ model: VideoExportModel,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(30)
        while model.isRunning || model.hasWaitingJobs {
            guard Date() < deadline else {
                return XCTFail("the queue never came to its end", file: file, line: line)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Opened by a test to let a job it holds end.
    private final class Gate: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
    }

    // MARK: Export… renders now

    /// The case seen: Add to Queue, then Export…. The queue runs, and takes
    /// the job that waited first.
    func testExportStartsAQueueThatAddToQueueHeld() async throws {
        let model = VideoExportModel()
        model.enqueue(input: missingVideo(), outputURL: output("added"), startImmediately: false)
        XCTAssertEqual(model.jobs.count, 1)
        XCTAssertTrue(model.queuePaused, "Add to Queue holds the queue")
        XCTAssertFalse(model.isRunning)

        model.enqueue(input: missingVideo(), outputURL: output("exported"), startImmediately: true)
        XCTAssertEqual(model.jobs.count, 2)
        XCTAssertFalse(model.queuePaused, "Export… lets the queue run")
        XCTAssertTrue(model.isRunning, "and it runs at once")
        XCTAssertFalse(model.jobs[0].state.isWaiting, "the job that waited first is taken first")
        XCTAssertTrue(model.jobs[1].state.isWaiting)

        try await drained(model)
        XCTAssertFalse(model.jobs.contains { $0.state.isWaiting }, "both were run")
    }

    /// Pause pressed during a job holds what waits; Export… pressed then
    /// lets it all run, behind the job that is being written.
    func testExportAfterAPauseLetsTheWaitingJobsRun() async throws {
        let gate = Gate()
        defer { gate.semaphore.signal() }   // whatever fails, the held job ends
        let model = VideoExportModel()
        let first = output("running")
        model.enqueueDCP(title: "Running", detail: "", outputURL: first, write: { _ in
            gate.semaphore.wait()
            return [first]
        })
        XCTAssertTrue(model.isRunning)
        model.pauseQueue()
        model.enqueueDCP(title: "Waiting", detail: "", outputURL: output("waiting"), write: { _ in [] })
        XCTAssertTrue(model.jobs[1].state.isWaiting)

        model.enqueue(input: missingVideo(), outputURL: output("exported"), startImmediately: true)
        XCTAssertFalse(model.queuePaused)
        XCTAssertEqual(model.jobs.count, 3)
        XCTAssertTrue(model.jobs[1].state.isWaiting, "one job at a time: it waits for the one being written")

        gate.semaphore.signal()
        try await drained(model)
        XCTAssertFalse(model.jobs.contains { $0.state.isWaiting })
    }

    /// Export… with nothing queued before it is what it always was.
    func testExportOnAnEmptyQueueRunsAtOnce() async throws {
        let model = VideoExportModel()
        model.enqueue(input: missingVideo(), outputURL: output("alone"), startImmediately: true)
        XCTAssertEqual(model.jobs.count, 1)
        XCTAssertFalse(model.queuePaused)
        XCTAssertTrue(model.isRunning)
        try await drained(model)
    }

    /// Add to Queue is what it always was: every job waits for Start.
    func testAddToQueueStillHoldsEveryJob() async throws {
        let model = VideoExportModel()
        model.enqueue(input: missingVideo(), outputURL: output("one"), startImmediately: false)
        model.enqueue(input: missingVideo(), outputURL: output("two"), startImmediately: false)
        XCTAssertEqual(model.jobs.count, 2)
        XCTAssertTrue(model.queuePaused)
        XCTAssertFalse(model.isRunning)
        XCTAssertTrue(model.jobs.allSatisfy { $0.state.isWaiting })

        model.startQueue()
        XCTAssertTrue(model.isRunning)
        try await drained(model)
    }

    /// An Export… that queues nothing — nothing to export — must not leave
    /// the queue neither held nor running: no Start button would be drawn
    /// over jobs that wait for one.
    func testAnExportThatQueuesNothingDoesNotStrandTheJobsThatWait() async throws {
        let model = VideoExportModel()
        model.enqueue(input: missingVideo(), outputURL: output("added"), startImmediately: false)
        XCTAssertEqual(model.jobs.count, 1)

        model.enqueue(input: VideoExportInput(), outputURL: output("nothing"), startImmediately: true)
        XCTAssertEqual(model.jobs.count, 1, "nothing to export: nothing queued")
        XCTAssertTrue(model.queuePaused || model.isRunning || !model.hasWaitingJobs,
                      "a job waits on a queue that is neither held nor running")
        model.startQueue()
        try await drained(model)
    }

    // MARK: Export… of a DCP whose sound is still to be read

    /// The job of such a DCP is added after a wait. The queue does not wait
    /// for it: it runs from the press.
    func testExportOfADCPStillToBeReadStartsTheHeldQueueAtOnce() async throws {
        let model = VideoExportModel()
        model.enqueue(input: missingVideo(), outputURL: output("added"), startImmediately: false)
        XCTAssertTrue(model.queuePaused)

        model.enqueue(input: unreadDCP(), outputURL: output("exported"), startImmediately: true)
        XCTAssertFalse(model.queuePaused, "the queue runs from the press")
        XCTAssertTrue(model.isRunning)
        XCTAssertEqual(model.jobs.count, 1, "its own job comes once the sound has been read")

        try await queued(2, in: model)
        try await drained(model)
        XCTAssertFalse(model.jobs.contains { $0.state.isWaiting }, "both were run")
    }

    /// Pause pressed while Export… reads the sound is the later word: the
    /// job is added to a held queue and stays there. (Letting the queue go
    /// once the job was ready, as a first version of this correction did,
    /// undid the Pause.)
    func testAPausePressedWhileExportReadsTheSoundStands() async throws {
        let gate = Gate()
        defer { gate.semaphore.signal() }   // whatever fails, the held job ends
        let model = VideoExportModel()
        let first = output("running")
        model.enqueueDCP(title: "Running", detail: "", outputURL: first, write: { _ in
            gate.semaphore.wait()
            return [first]
        })
        model.enqueue(input: unreadDCP(), outputURL: output("exported"), startImmediately: true)
        XCTAssertEqual(model.jobs.count, 1, "still reading the sound")
        model.pauseQueue()

        try await queued(2, in: model)
        XCTAssertTrue(model.queuePaused, "the Pause pressed after Export… stands")
        XCTAssertTrue(model.jobs[1].state.isWaiting)

        gate.semaphore.signal()
        let deadline = Date().addingTimeInterval(30)
        while model.isRunning, Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(model.isRunning)
        XCTAssertTrue(model.jobs[1].state.isWaiting, "held: it did not start behind the job that ended")

        model.startQueue()
        try await drained(model)
    }

    // MARK: The queue says when it stops

    /// What a window redrawn after each change of the queue reads: after the
    /// last change, "not running".
    func testTheQueueSaysSoWhenItsLastJobHasEnded() async throws {
        @MainActor final class Redraws {
            var running: [Bool] = []
        }
        let redraws = Redraws()
        let model = VideoExportModel()
        // As SwiftUI does: told that something is about to change, look
        // again once it has.
        let watching = model.objectWillChange.sink { [weak model] _ in
            Task { @MainActor in
                if let model { redraws.running.append(model.isRunning) }
            }
        }
        defer { watching.cancel() }

        model.enqueueDCP(title: "Only", detail: "", outputURL: output("only"), write: { _ in [] })
        XCTAssertTrue(model.isRunning)
        try await drained(model)
        // The redraw the last change asked for.
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertFalse(redraws.running.isEmpty)
        XCTAssertEqual(redraws.running.last, false,
                       "the last a window heard of the queue, it was still running: Pause stays drawn")
    }

    /// The same when the last job fails or is one of several.
    func testTheQueueSaysSoAfterSeveralJobsAndAFailure() async throws {
        @MainActor final class Redraws {
            var running: [Bool] = []
        }
        let redraws = Redraws()
        let model = VideoExportModel()
        let watching = model.objectWillChange.sink { [weak model] _ in
            Task { @MainActor in
                if let model { redraws.running.append(model.isRunning) }
            }
        }
        defer { watching.cancel() }

        model.enqueueDCP(title: "First", detail: "", outputURL: output("first"), write: { _ in [] })
        model.enqueue(input: missingVideo(), outputURL: output("fails"), startImmediately: true)
        XCTAssertEqual(model.jobs.count, 2)
        try await drained(model)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(redraws.running.last, false)
        XCTAssertTrue(redraws.running.contains(true), "it was seen running on the way")
    }
}
