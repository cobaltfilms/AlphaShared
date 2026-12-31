import AppKit

// MARK: - Quitting while Export Video is rendering
//
// Export Video has a queue of its own, in a window of its own, and the app
// that hosts it never held it: Quit asked about unsaved changes — and, in
// AlphaDCP, about a package being written — and nothing about a master forty
// minutes into its render. The process ended, the encoder with it, and a file
// that will not open was left under the name of the finished one.
//
// The queues say here what quitting would lose. The host asks, beside its own
// questions, from `applicationShouldTerminate`:
//
//     VideoExportQuitQuestion.current()?.ask() ?? true

public struct VideoExportQuitQuestion: Equatable {

    /// The file being rendered, by its name.
    public var running: String?
    /// The renders waiting behind it, or on a paused queue.
    public var waiting: Int

    /// Nil when quitting loses no render: nothing is being written and
    /// nothing waits. A finished file is on disk and a cancelled one is gone.
    public init?(running: String?, waiting: Int) {
        guard running != nil || waiting > 0 else { return nil }
        self.running = running
        self.waiting = waiting
    }

    /// What the Export Video queues of this app hold now, or nil when
    /// quitting loses nothing.
    @MainActor
    public static func current() -> VideoExportQuitQuestion? {
        let state = VideoExportModel.queueState()
        return VideoExportQuitQuestion(running: state.running, waiting: state.waiting)
    }

    public var messageText: String {
        running != nil
            ? String(localized: "An export is still running. Quit anyway?")
            : String(localized: "Exports are still waiting. Quit anyway?")
    }

    public var informativeText: String {
        // The count is handed over as text, so the sentence has one form in
        // every language and no plural to agree with.
        let waitingText = "\(waiting)"
        guard let running else {
            return String(localized: "Exports waiting in the queue: \(waitingText). If you quit, they are not written.")
        }
        let lost = String(localized: "“\(running)” is not finished. If you quit, it stops and has to be exported again from the start.")
        guard waiting > 0 else { return lost }
        return lost + " " + String(localized: "Exports waiting behind it: \(waitingText).")
    }

    /// True to quit. Staying is the default button: the answer nobody reads
    /// must not be the one that throws the render away.
    @MainActor
    public func ask() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = messageText
        alert.informativeText = informativeText
        alert.addButton(withTitle: String(localized: "Keep Exporting"))
        let quit = alert.addButton(withTitle: String(localized: "Quit"))
        quit.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
