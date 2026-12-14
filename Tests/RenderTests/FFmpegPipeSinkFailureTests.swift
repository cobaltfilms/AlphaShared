import XCTest
import CoreVideo
@testable import AlphaSubRender

/// An ffmpeg that dies in the middle of an export. Writing the next frame to
/// its stdin used to raise SIGPIPE, which ends the whole app; and when the
/// write did fail, the export's error path only cancelled the sink, so the
/// operator saw "broken pipe" and never what ffmpeg said. The tool here exits
/// at once, without reading a byte.
final class FFmpegPipeSinkFailureTests: XCTestCase {

    private func frame(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw XCTSkip("CVPixelBufferCreate failed: \(status)")
        }
        return buffer
    }

    func testADeadEncoderIsReportedWithWhatItSaid() throws {
        let sink = FFmpegPipeSink(tool: "/bin/sh", arguments: ["-c", "echo boom >&2; exit 3"],
                                  width: 256, height: 256)
        let buffer = try frame(width: 256, height: 256)
        try sink.start()
        // 256 KB a frame: the first write is already more than the pipe
        // holds, so it fails as soon as the tool has gone.
        var thrown: Error?
        for _ in 0..<200 {
            do { try sink.append(buffer) } catch { thrown = error; break }
        }
        let error = try XCTUnwrap(thrown, "writing to a tool that exited never failed")
        guard case FFmpegPipeSink.PipeError.encodeFailed(let status, let stderr) = error else {
            return XCTFail("expected encodeFailed, got \(error)")
        }
        XCTAssertEqual(status, 3)
        XCTAssertTrue(stderr.contains("boom"), stderr)
        let message = error.localizedDescription
        XCTAssertTrue(message.contains("boom") && message.contains("3"), message)
        // What the export does next on any error.
        sink.cancel()
    }
}
