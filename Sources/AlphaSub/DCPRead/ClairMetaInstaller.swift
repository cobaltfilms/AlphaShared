import Foundation
import AlphaSubCore

// MARK: - Installing ClairMeta
//
// ClairMeta is LGPL Python, run purely as a subprocess (see `DCPValidator`).
// Until now the app could only tell an operator it was missing and print
// `pip3 install clairmeta` at them, which fails on most modern Macs for a
// reason the message does not mention: a Homebrew or python.org interpreter is
// an "externally managed environment" (PEP 668) and refuses to install into
// itself. The operator is then one search away from `--break-system-packages`,
// which is exactly what it sounds like.
//
// So AlphaDCP installs into a virtual environment it owns, under Application
// Support. Nothing outside that directory is touched, the system Python keeps
// its guarantees, and removing the app's support folder removes the install
// completely. `DCPValidator.pythonCandidates` looks there first, so a package
// installed here is found before any the machine happens to have.

public enum ClairMetaInstaller {

    /// The virtual environment this app manages.
    public static var venvDirectory: URL {
        AppPaths.applicationSupportDirectory
            .appendingPathComponent("ClairMeta", isDirectory: true)
            .appendingPathComponent("venv", isDirectory: true)
    }

    /// The interpreter inside it — the one `DCPValidator` probes first.
    public static var venvPython: String {
        venvDirectory.appendingPathComponent("bin/python3").path
    }

    /// Whether the managed environment exists at all. Says nothing about
    /// whether ClairMeta imports from it — `DCPValidator` answers that, and it
    /// is the only answer that counts.
    public static var isInstalledHere: Bool {
        FileManager.default.isExecutableFile(atPath: venvPython)
    }

    public enum InstallError: LocalizedError {
        case noPython
        case step(String, Int32, String)

        public var errorDescription: String? {
            switch self {
            case .noPython:
                return String(localized: "No Python 3 was found. Install Python 3 (python.org or “brew install python”) and try again.")
            case .step(let what, let status, let output):
                let tail = output.split(separator: "\n").suffix(12).joined(separator: "\n")
                // `status` interpolated as a String: Swift emits %lld for an
                // integer, which would not match the %@ key in the catalog and
                // would ship this message in English in every language.
                return String(localized: "\(what) failed (exit \(String(status))).\n\n\(tail)")
            }
        }
    }

    /// A python3 capable of BUILDING the environment.
    ///
    /// Deliberately not `DCPValidator.resolvePython()`: that one answers "which
    /// interpreter already has ClairMeta", and at install time the answer is
    /// none. Any Python 3 with `venv` will do here, and the managed environment
    /// is what the validator will find afterwards.
    private static func hostPython() -> String? {
        let candidates = [
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
            "/usr/bin/python3",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    /// Creates the environment and installs ClairMeta into it.
    ///
    /// `log` receives output line-by-line as it arrives so the sheet can show
    /// progress: a pip install of ClairMeta and its dependencies takes minutes
    /// on a cold cache, and a window that says nothing for that long reads as a
    /// hang. Called off the main actor; `log` is invoked on the main actor.
    public static func install(log: @escaping @MainActor (String) -> Void) async throws {
        guard let python = hostPython() else { throw InstallError.noPython }

        try? FileManager.default.createDirectory(
            at: venvDirectory.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        if !isInstalledHere {
            await log(String(localized: "Creating a Python environment for ClairMeta…"))
            try await run(python, ["-m", "venv", venvDirectory.path],
                          describing: String(localized: "Creating the environment"), log: log)
        }

        // pip itself first: the wheels ClairMeta depends on need a pip recent
        // enough to recognise their metadata, and the one a fresh venv ships is
        // whatever the host interpreter was built with.
        await log(String(localized: "Updating pip…"))
        try await run(venvPython, ["-m", "pip", "install", "--upgrade", "pip"],
                      describing: String(localized: "Updating pip"), log: log)

        await log(String(localized: "Installing ClairMeta…"))
        try await run(venvPython, ["-m", "pip", "install", "--upgrade", "clairmeta"],
                      describing: String(localized: "Installing ClairMeta"), log: log)

        // Prove it imports rather than trusting pip's exit code: a package can
        // install cleanly and still fail to load (a missing native dependency),
        // and finding that out now beats finding it out during a QC run.
        await log(String(localized: "Verifying…"))
        try await run(venvPython, ["-c", "import clairmeta; print(clairmeta.__version__)"],
                      describing: String(localized: "Verifying the installation"), log: log)

        // The validator caches which interpreter has ClairMeta, and that cache
        // was populated with "none" before this ran.
        DCPValidator.invalidatePythonCache()
        await log(String(localized: "ClairMeta is installed."))
    }

    /// Removes the managed environment. The machine's own Python installs are
    /// untouched — this only undoes what `install` did.
    public static func uninstall() throws {
        let directory = venvDirectory.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        DCPValidator.invalidatePythonCache()
    }

    /// Runs one step, streaming its combined output to `log`.
    private static func run(_ executable: String,
                            _ arguments: [String],
                            describing what: String,
                            log: @escaping @MainActor (String) -> Void) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        // A venv's pip writes to a directory the sandbox may not have granted;
        // clearing PYTHONHOME/PYTHONPATH also stops a stray shell environment
        // from pointing the new interpreter at another install's libraries.
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONHOME"] = nil
        environment["PYTHONPATH"] = nil
        environment["PIP_REQUIRE_VIRTUALENV"] = "false"
        process.environment = environment

        var collected = ""
        // Drain concurrently with the wait. Reading only after `waitUntilExit`
        // deadlocks as soon as the output exceeds the pipe buffer, and pip is
        // far more verbose than 64 KB.
        let handle = pipe.fileHandleForReading
        let drain = Task.detached(priority: .utility) { () -> String in
            var text = ""
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                guard let piece = String(data: chunk, encoding: .utf8) else { continue }
                text += piece
                for line in piece.split(separator: "\n", omittingEmptySubsequences: true) {
                    let message = String(line)
                    await MainActor.run { log(message) }
                }
            }
            return text
        }

        try process.run()
        process.waitUntilExit()
        collected = await drain.value

        guard process.terminationStatus == 0 else {
            throw InstallError.step(what, process.terminationStatus, collected)
        }
    }
}
