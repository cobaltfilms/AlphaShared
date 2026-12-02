import XCTest
@testable import AlphaSubDCPRead

// MARK: - The ClairMeta the app ships
//
// QC said "ClairMeta not found" on a Mac nobody had run the installer on. A
// build that carries its own interpreter has to find it before anything the
// machine happens to have, run it without writing into its own signed bundle,
// and fall back to the machine's Python where the bundled one cannot run.

final class BundledClairMetaTests: XCTestCase {

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphasub-bundled-cm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A runtime whose `python3` is a link to a real executable of this Mac's
    /// architecture — the layout the build script produces.
    private func installRuntime(in resources: URL, linkingTo target: String = "/bin/ls") throws -> String {
        let bin = resources.appendingPathComponent("clairmeta-runtime/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let python = bin.appendingPathComponent("python3")
        try FileManager.default.createSymbolicLink(atPath: python.path, withDestinationPath: target)
        return python.path
    }

    func testTheRuntimeIsFoundUnderAnyResourceRoot() throws {
        let first = root.appendingPathComponent("A.bundle"), second = root.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        let python = try installRuntime(in: second)
        XCTAssertEqual(DCPValidator.bundledPython(in: [first, second]), python)
    }

    func testABuildWithoutARuntimeHasNone() {
        XCTAssertNil(DCPValidator.bundledPython(in: [root]))
    }

    /// The question is "can this Mac run it", asked through
    /// `ExecutableArchitecture.canExecute` — whose own tests cover the case
    /// that matters, an arm64 interpreter on an Intel Mac. Here: that the
    /// lookup asks it at all, and does not settle for the file being there.
    func testARuntimeThatCannotBeRunIsNotOffered() throws {
        let bin = root.appendingPathComponent("clairmeta-runtime/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let python = bin.appendingPathComponent("python3")
        try Data([0xfe, 0xed, 0xfa, 0xcf, 0x01, 0x00, 0x00, 0x0c]).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: python.path)
        XCTAssertNil(DCPValidator.bundledPython(in: [root]))
    }

    func testTheBundledInterpreterIsTriedBeforeAnyOther() throws {
        let python = try installRuntime(in: root)
        let candidates = DCPValidator.pythonCandidates(bundled: python)
        XCTAssertEqual(candidates.first, python)
        XCTAssertEqual(candidates.dropFirst().first, ClairMetaInstaller.venvPython,
                       "then the environment the installer sheet builds, as before")
        XCTAssertEqual(DCPValidator.pythonCandidates(bundled: nil).first, ClairMetaInstaller.venvPython)
    }

    /// Python writes __pycache__ beside what it compiles; beside these modules
    /// is inside a signed app.
    func testTheBundledInterpreterNeverWritesIntoTheBundle() throws {
        let python = try installRuntime(in: root)
        XCTAssertEqual(DCPValidator.interpreterFlags(for: python), ["-B", "-s"])
        let env = DCPValidator.environment(for: python, base: [
            "PATH": "/usr/bin", "PYTHONHOME": "/opt/elsewhere", "PYTHONPATH": "/opt/elsewhere/lib",
        ])
        XCTAssertEqual(env["PYTHONDONTWRITEBYTECODE"], "1")
        XCTAssertNil(env["PYTHONHOME"], "another install's home would give it another install's library")
        XCTAssertNil(env["PYTHONPATH"])
        XCTAssertEqual(env["PATH"], "/usr/bin")
    }

    func testAnyOtherInterpreterRunsAsItWasSetUp() {
        let python = "/opt/homebrew/bin/python3"
        XCTAssertEqual(DCPValidator.interpreterFlags(for: python), [])
        let base = ["PYTHONPATH": "/somewhere", "PATH": "/usr/bin"]
        XCTAssertEqual(DCPValidator.environment(for: python, base: base), base)
    }
}
