import XCTest
@testable import AlphaSubCore

/// ffmpeg is never run from the folder the retired FFmpegInstaller downloaded
/// into (security review 2026-12-01, M7): a user-writable place where an
/// unverified binary, quarantine stripped, used to win over Homebrew's.
final class FFToolLocationTests: XCTestCase {

    func testNoCandidateIsInApplicationSupport() {
        let support = AppPaths.applicationSupportDirectory.path
        for name in ["ffmpeg", "ffprobe"] {
            let candidates = FFTool.fixedCandidates(name)
            XCTAssertFalse(candidates.isEmpty)
            for candidate in candidates {
                XCTAssertFalse(candidate.hasPrefix(support), candidate)
                XCTAssertFalse(candidate.contains("/Application Support/"), candidate)
            }
            if let resolved = FFTool.path(name) {
                XCTAssertFalse(resolved.hasPrefix(support), resolved)
            }
        }
    }
}
