import XCTest
@testable import AlphaSubCore

/// The bundle-swap helper takes paths as arguments and logs privately
/// (security review 2026-12-01, L7). It used to interpolate the paths into
/// double-quoted shell and log to a predictable /tmp/alphasub-update-<pid>.log.
final class UpdateHelperScriptTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-helper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testScriptIsConstantAndPrivate() throws {
        XCTAssertFalse(UpdateHelperScript.text.contains("/tmp/"))
        XCTAssertTrue(UpdateHelperScript.text.contains(#"pid="$1"; dest="$2"; new="$3"; log="$4"; launch="$5""#))
        let (script, log) = try UpdateHelperScript.prepare(in: dir)
        XCTAssertEqual(try mode(script), 0o700)
        XCTAssertEqual(try mode(log), 0o600)
        XCTAssertNotEqual(script.lastPathComponent, try UpdateHelperScript.prepare(in: dir).script.lastPathComponent)

        let syntax = Process()
        syntax.executableURL = URL(fileURLWithPath: "/bin/bash")
        syntax.arguments = ["-n", script.path]
        try syntax.run()
        syntax.waitUntilExit()
        XCTAssertEqual(syntax.terminationStatus, 0)

        let args = UpdateHelperScript.launchArguments(
            script: script, pid: 42, installed: URL(fileURLWithPath: "/Applications/A.app"),
            replacement: dir.appendingPathComponent("B.app"), log: log)
        XCTAssertEqual(Array(args.prefix(3)), ["-c", #"("$0" "$@" &)"#, script.path])
        XCTAssertEqual(Array(args.dropFirst(3)),
                       ["42", "/Applications/A.app", dir.appendingPathComponent("B.app").path,
                        log.path, "/usr/bin/open"])
    }

    /// The whole swap, in temporary folders, with paths that were shell
    /// syntax to the old script; `/usr/bin/true` stands in for `open`.
    func testHostilePathsAreJustPaths() throws {
        let installed = dir.appendingPathComponent(#"Old"$(touch PWNED)".app"#)
        let replacement = dir.appendingPathComponent("New $(touch PWNED2) `touch PWNED3`.app")
        for (bundle, marker) in [(installed, "old"), (replacement, "new")] {
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: bundle.appendingPathComponent("marker"))
        }
        let (script, log) = try UpdateHelperScript.prepare(in: dir)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        // PID 99999999 cannot exist (macOS caps PIDs at 99998): nothing is
        // waited for, and nothing is killed.
        helper.arguments = [script.path, "99999999", installed.path, replacement.path, log.path, "/usr/bin/true"]
        helper.currentDirectoryURL = dir
        try helper.run()
        helper.waitUntilExit()
        XCTAssertEqual(helper.terminationStatus, 0)

        XCTAssertEqual(try String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8), "new")
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.path + ".old"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: script.path), "the script removes itself")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains { $0.hasPrefix("PWNED") }, "\(names)")
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("done"))
    }
}
