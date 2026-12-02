import Foundation
import XCTest

/// Test inputs that are not distributed with AlphaShared: real subtitle files
/// and real DCPs that belong to their rights holders. Tests that need one look
/// for it in a folder named by an environment variable and skip when the
/// variable is unset or the file is missing, so a plain `swift test` on a
/// fresh clone passes without them.
///
/// - `ALPHASHARED_PRIVATE_SAMPLES`: subtitle samples (`srt/`, `stl/`,
///   `dcp_xml/`, `mvtt/`, `encrypted_dcp/`, …), laid out as `README.md` says.
/// - `ALPHASHARED_FIXTURES`: media fixtures (DCP packages, MXF files,
///   certificates, test movies).
///
/// The same file is copied into each test target that needs it, because test
/// targets cannot share source without an extra package target.
enum PrivateFixtures {
    static let samplesVariable = "ALPHASHARED_PRIVATE_SAMPLES"
    static let fixturesVariable = "ALPHASHARED_FIXTURES"

    /// `$ALPHASHARED_PRIVATE_SAMPLES/<path>`. When the variable is unset the
    /// URL points into a folder that never exists, so existence checks fail
    /// and the test skips.
    static func sample(_ path: String) -> URL { url(samplesVariable, path) }

    /// `$ALPHASHARED_FIXTURES/<path>`, with the same rule when unset.
    static func fixture(_ path: String) -> URL { url(fixturesVariable, path) }

    /// The ALPHASHARED_FIXTURES folder itself, for tests that look through it.
    static var fixturesRoot: URL { url(fixturesVariable, "") }

    /// The sample at `path`, or an `XCTSkip` naming where it should be.
    static func requireSample(_ path: String) throws -> URL {
        try require(sample(path), path, samplesVariable)
    }

    /// The fixture at `path`, or an `XCTSkip` naming where it should be.
    static func requireFixture(_ path: String) throws -> URL {
        try require(fixture(path), path, fixturesVariable)
    }

    /// Skip message for a test that checks existence itself.
    static func skipMessage(_ path: String, in variable: String) -> String {
        "private fixture '\(path)' not available — set \(variable) to a folder that holds it"
    }

    private static func require(_ url: URL, _ path: String, _ variable: String) throws -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip(skipMessage(path, in: variable))
        }
        return url
    }

    private static func url(_ variable: String, _ path: String) -> URL {
        let value = ProcessInfo.processInfo.environment[variable] ?? ""
        let root = value.isEmpty ? "/var/empty/\(variable)-unset" : value
        return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(path)
    }
}
