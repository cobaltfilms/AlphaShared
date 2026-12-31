import XCTest
@testable import AlphaSubUI

/// Installing an update ends the app with `exit(0)`, which passes every
/// question Quit would have asked: an export still running went with it
/// without a word, and so did unsaved changes. The app is now asked first,
/// and told when it is about to end.
@MainActor
final class UpdateQuitGateTests: XCTestCase {

    private struct HelperFailed: Error {}

    /// The steps taken, in the order they were.
    @MainActor
    private final class Steps {
        var taken: [String] = []
    }

    private func run(mayQuit answer: Bool?, helperFails: Bool = false,
                     tellsTheApp: Bool = true) -> (steps: [String], ended: Bool?) {
        let steps = Steps()
        var asks: (@MainActor () -> Bool)?
        if let answer {
            asks = { steps.taken.append("ask"); return answer }
        }
        var tells: (@MainActor () -> Void)?
        if tellsTheApp {
            tells = { steps.taken.append("told") }
        }
        var ended: Bool?
        do {
            ended = try UpdateQuitGate.run(
                mayQuit: asks,
                startHelper: {
                    steps.taken.append("helper")
                    if helperFails { throw HelperFailed() }
                },
                willQuit: tells,
                end: { steps.taken.append("end") })
        } catch {
            ended = nil
        }
        return (steps.taken, ended)
    }

    func testAnAppThatAnswersNoIsLeftRunningWithNothingStarted() {
        let result = run(mayQuit: false)
        XCTAssertEqual(result.steps, ["ask"],
                       "the helper waits for the app to end and then swaps it: it must not be started")
        XCTAssertEqual(result.ended, false)
    }

    func testAnAppThatAnswersYesIsSwappedThenToldThenEnded() {
        let result = run(mayQuit: true)
        XCTAssertEqual(result.steps, ["ask", "helper", "told", "end"])
        XCTAssertEqual(result.ended, true)
    }

    /// A helper that cannot be started leaves an app that goes on running:
    /// it must not have been told it was ending — AlphaDCP stops its checks
    /// and clears the running export's empty folders when it is.
    func testAHelperThatCannotStartNeitherTellsNorEndsTheApp() {
        let result = run(mayQuit: true, helperFails: true)
        XCTAssertEqual(result.steps, ["ask", "helper"])
        XCTAssertNil(result.ended, "the failure is thrown, to be shown as one")
    }

    /// An app that sets nothing has nothing to ask: the update goes on, as
    /// it did.
    func testAnAppThatAsksNothingIsEndedAsBefore() {
        XCTAssertEqual(run(mayQuit: nil, tellsTheApp: false).steps, ["helper", "end"])
        XCTAssertEqual(run(mayQuit: nil).steps, ["helper", "told", "end"])
    }

    func testTheUpdaterCarriesTheAppsAnswers() {
        let updater = UpdateManager(feed: .alphaDCP)
        XCTAssertNil(updater.mayQuitToInstall)
        XCTAssertNil(updater.willQuitToInstall)
        var told = 0
        updater.mayQuitToInstall = { false }
        updater.willQuitToInstall = { told += 1 }
        XCTAssertEqual(updater.mayQuitToInstall?(), false)
        updater.willQuitToInstall?()
        XCTAssertEqual(told, 1)
    }
}
