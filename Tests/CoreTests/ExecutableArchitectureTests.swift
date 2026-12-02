import XCTest
@testable import AlphaSubCore

/// Whether a bundled tool can actually run on the Mac in front of the user.
///
/// The release machine is Apple Silicon, so the bundled asdcp binaries are
/// arm64-only. `FileManager.isExecutableFile` says yes to those on an Intel Mac
/// too — it tests the `+x` bit — so every asdcp resolver took the bundled copy
/// and died in `posix_spawn` with "Bad CPU type in executable", never reaching
/// the `/usr/local/bin` Homebrew fallback that exists for that exact case.
final class ExecutableArchitectureTests: XCTestCase {

    typealias CPU = ExecutableArchitecture.CPUType

    // MARK: The decision

    /// The bug, stated: an arm64-only tool is useless on an Intel Mac.
    func testArm64OnlyToolIsRefusedOnIntel() {
        XCTAssertFalse(ExecutableArchitecture.canRun([.arm64], on: [.x86_64]))
    }

    /// …and fine on Apple Silicon, which is why it went unnoticed.
    func testArm64OnlyToolIsAcceptedOnAppleSilicon() {
        XCTAssertTrue(ExecutableArchitecture.canRun([.arm64], on: [.arm64, .x86_64]))
    }

    /// A universal tool runs anywhere. This is what ffmpeg ships as, and what
    /// asdcp should ship as.
    func testUniversalToolRunsOnBothHosts() {
        XCTAssertTrue(ExecutableArchitecture.canRun([.arm64, .x86_64], on: [.x86_64]))
        XCTAssertTrue(ExecutableArchitecture.canRun([.arm64, .x86_64], on: [.arm64, .x86_64]))
    }

    /// An x86_64-only tool still runs on Apple Silicon, through Rosetta. The
    /// asymmetry with the first test is the whole point.
    func testIntelOnlyToolIsAcceptedOnAppleSiliconViaRosetta() {
        XCTAssertTrue(ExecutableArchitecture.canRun([.x86_64], on: [.arm64, .x86_64]))
    }

    /// Something that is not Mach-O at all — a shell script with a shebang —
    /// is the kernel's business, not ours. Refusing those would break tools
    /// that have always worked.
    func testNonMachOIsAccepted() {
        XCTAssertTrue(ExecutableArchitecture.canRun([], on: [.x86_64]))
    }

    // MARK: Reading the header

    private func write(_ bytes: [UInt8], _ name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("archtest-\(UUID().uuidString)-\(name)")
        try Data(bytes).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                              ofItemAtPath: url.path)
        return url.path
    }

    /// A thin arm64 Mach-O: magic then cputype, big-endian form.
    func testReadsThinArm64() throws {
        let path = try write([0xfe, 0xed, 0xfa, 0xcf, 0x01, 0x00, 0x00, 0x0c], "thin-arm64")
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ExecutableArchitecture.architectures(atPath: path), [.arm64])
    }

    /// The same header byte-swapped, which is how it appears on the other
    /// endianness.
    func testReadsByteSwappedThinX86() throws {
        let path = try write([0xce, 0xfa, 0xed, 0xfe, 0x07, 0x00, 0x00, 0x01], "thin-x86-swapped")
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ExecutableArchitecture.architectures(atPath: path), [.x86_64])
    }

    /// A universal binary: fat magic, a count, then one entry per slice. Fat
    /// headers are always big-endian.
    func testReadsFatBinaryWithBothSlices() throws {
        var bytes: [UInt8] = [0xca, 0xfe, 0xba, 0xbe, 0x00, 0x00, 0x00, 0x02]
        bytes += [0x01, 0x00, 0x00, 0x07] + [UInt8](repeating: 0, count: 16)  // x86_64
        bytes += [0x01, 0x00, 0x00, 0x0c] + [UInt8](repeating: 0, count: 16)  // arm64
        let path = try write(bytes, "fat")
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ExecutableArchitecture.architectures(atPath: path), [.x86_64, .arm64])
    }

    func testNonMachOFileReportsNoArchitectures() throws {
        let path = try write(Array("#!/bin/sh\necho hi\n".utf8), "script")
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(ExecutableArchitecture.architectures(atPath: path).isEmpty)
        XCTAssertTrue(ExecutableArchitecture.canExecute(atPath: path),
                      "a shell script is runnable even though it has no slices")
    }

    func testMissingFileIsNotExecutable() {
        XCTAssertFalse(ExecutableArchitecture.canExecute(atPath: "/nope/does/not/exist"))
        XCTAssertTrue(ExecutableArchitecture.architectures(atPath: "/nope/does/not/exist").isEmpty)
    }

    /// A file without the +x bit is refused whatever it contains.
    func testNonExecutablePermissionIsRefused() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("archtest-noexec-\(UUID().uuidString)")
        try Data([0xfe, 0xed, 0xfa, 0xcf, 0x01, 0x00, 0x00, 0x0c]).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertFalse(ExecutableArchitecture.canExecute(atPath: url.path))
    }

    // MARK: Against the real system

    /// `/bin/sh` is universal on every supported Mac — a sanity check that the
    /// parser agrees with reality, not just with fixtures I wrote.
    func testSystemShellIsRunnableHere() {
        XCTAssertTrue(ExecutableArchitecture.canExecute(atPath: "/bin/sh"))
        XCTAssertFalse(ExecutableArchitecture.architectures(atPath: "/bin/sh").isEmpty)
    }
}
