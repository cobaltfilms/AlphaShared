import XCTest
import AlphaSubRender
@testable import AlphaSubVideoExport

/// Export Video has a queue of its own and Quit asked nothing about it: the
/// app ended, the encoder with it, and a file that will not open was left
/// under the name of the finished one.
@MainActor
final class VideoExportQuitQuestionTests: XCTestCase {

    func testNothingRunningAndNothingWaitingAsksNothing() {
        XCTAssertNil(VideoExportQuitQuestion(running: nil, waiting: 0))
    }

    func testARenderInProgressIsNamed() throws {
        let question = try XCTUnwrap(VideoExportQuitQuestion(running: "Film_ProRes422HQ.mov", waiting: 0))
        XCTAssertEqual(question.messageText, "An export is still running. Quit anyway?")
        XCTAssertTrue(question.informativeText.contains("“Film_ProRes422HQ.mov”"), question.informativeText)
        XCTAssertFalse(question.informativeText.contains("waiting"), question.informativeText)
    }

    func testTheJobsWaitingBehindItAreCounted() throws {
        let question = try XCTUnwrap(VideoExportQuitQuestion(running: "Film.mov", waiting: 2))
        XCTAssertTrue(question.informativeText.hasSuffix("Exports waiting behind it: 2."), question.informativeText)
    }

    func testAPausedQueueThatHoldsJobsIsAskedAboutToo() throws {
        let question = try XCTUnwrap(VideoExportQuitQuestion(running: nil, waiting: 3))
        XCTAssertEqual(question.messageText, "Exports are still waiting. Quit anyway?")
        XCTAssertTrue(question.informativeText.contains("3"), question.informativeText)
    }

    /// The real queue: a job that is being written is seen by the question
    /// from the moment it starts to the moment it ends, and a job waiting on
    /// a paused queue is counted.
    func testTheQueueSaysWhatItIsWritingAndWhatWaits() async throws {
        final class Gate: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
        }
        let gate = Gate()
        let model = VideoExportModel()
        let running = URL(fileURLWithPath: "/tmp/quit-question-\(UUID().uuidString).mov")
        let before = VideoExportModel.queueState()

        model.enqueueDCP(title: "Running", detail: "", outputURL: running, write: { _ in
            gate.semaphore.wait()
            return [running]
        })
        XCTAssertEqual(VideoExportModel.queueState().running, running.lastPathComponent,
                       "said as soon as the job is started")
        XCTAssertNotNil(VideoExportQuitQuestion.current())

        // A second job, behind the first: it waits.
        model.enqueueDCP(title: "Waiting", detail: "",
                         outputURL: URL(fileURLWithPath: "/tmp/waiting.mov"), write: { _ in [] })
        XCTAssertEqual(VideoExportModel.queueState().waiting, before.waiting + 1)

        // Let both end: nothing of them is left to ask about.
        model.removeJob(model.jobs[1].id)
        XCTAssertEqual(VideoExportModel.queueState().waiting, before.waiting)
        gate.semaphore.signal()
        for _ in 0..<200 where VideoExportModel.queueState().running == running.lastPathComponent {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotEqual(VideoExportModel.queueState().running, running.lastPathComponent,
                          "a finished render is still said to be running")
    }

    /// A render goes on after its window is closed and its model released:
    /// the question still knows of it.
    func testARenderOutlivesItsWindow() async throws {
        final class Gate: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
        }
        let gate = Gate()
        let output = URL(fileURLWithPath: "/tmp/outlives-\(UUID().uuidString).mov")
        var model: VideoExportModel? = VideoExportModel()
        model?.enqueueDCP(title: "Running", detail: "", outputURL: output, write: { _ in
            gate.semaphore.wait()
            return [output]
        })
        model = nil
        XCTAssertEqual(VideoExportModel.queueState().running, output.lastPathComponent)
        gate.semaphore.signal()
        for _ in 0..<200 where VideoExportModel.queueState().running == output.lastPathComponent {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNotEqual(VideoExportModel.queueState().running, output.lastPathComponent)
    }
}
