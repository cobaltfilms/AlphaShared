import XCTest
import CoreVideo
import AlphaSubColor
@testable import AlphaSubJ2K

/// Cropping into a video before it is fitted into a DCI aspect. The case that
/// asked for it: a 2.39 film delivered inside an HD master, which must fill a
/// Scope container rather than arrive letterboxed inside one.
final class PictureCropTests: XCTestCase {

    func testAScopePictureInsideAnHDMasterIsFound() {
        XCTAssertEqual(DCDMFrameConverter.centeredCrop(sourceWidth: 1920, sourceHeight: 1080, ratio: 2.39),
                       CGRect(x: 0, y: 139, width: 1920, height: 803))
    }

    func testAPillarboxedPictureLosesItsSideBars() {
        XCTAssertEqual(DCDMFrameConverter.centeredCrop(sourceWidth: 1920, sourceHeight: 1080, ratio: 1.33),
                       CGRect(x: 242, y: 0, width: 1436, height: 1080))
    }

    func testASourceAlreadyAtTheRatioIsLeftWhole() {
        XCTAssertEqual(DCDMFrameConverter.centeredCrop(sourceWidth: 1998, sourceHeight: 1080, ratio: 1.85),
                       CGRect(x: 0, y: 0, width: 1998, height: 1080))
    }

    func testTheCroppedPictureFillsAScopeContainer() {
        let placed = DCDMFrameConverter.fit(sourceWidth: 1920, sourceHeight: 803,
                                            into: DCIAspect.scope.size(in: .k2))
        XCTAssertEqual(placed.width, 2048)
        XCTAssertEqual(placed.height, 857, accuracy: 1, "not letterboxed inside the Scope frame")
    }

    func testACropIsKeptInsideTheFrame() {
        let full = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(DCDMFrameConverter.clampedCrop(nil, sourceWidth: 1920, sourceHeight: 1080), full)
        XCTAssertEqual(DCDMFrameConverter.clampedCrop(CGRect(x: -10, y: -10, width: 5000, height: 5000),
                                                      sourceWidth: 1920, sourceHeight: 1080), full)
        XCTAssertEqual(DCDMFrameConverter.clampedCrop(CGRect(x: 5, y: 5, width: 1, height: 1),
                                                      sourceWidth: 1920, sourceHeight: 1080), full,
                       "a degenerate crop falls back to the whole frame")
    }

    /// End to end through Core Image: a letterboxed HD frame, cropped to its
    /// picture, fills the Scope essence to the top edge; uncropped, its bars
    /// come through as black.
    func testCroppingRemovesTheBarsFromTheEssence() throws {
        let buffer = try letterboxedFrame(width: 1920, height: 1080, picture: 139..<942)
        let profile = DCIProfile(container: .k2, aspect: .scope, frameRate: .fps24)
        let crop = DCDMFrameConverter.centeredCrop(sourceWidth: 1920, sourceHeight: 1080, ratio: 2.39)

        let cropped = try DCDMFrameConverter(profile: profile, sourceSpace: .rec709,
                                             adaptation: .none, sourceCrop: crop).planarFrame(from: buffer)
        let whole = try DCDMFrameConverter(profile: profile, sourceSpace: .rec709,
                                           adaptation: .none).planarFrame(from: buffer)

        let (w, h) = profile.size
        func luma(_ data: Data, row: Int, column: Int) -> UInt16 {
            data.withUnsafeBytes { raw in raw.bindMemory(to: UInt16.self)[w * h + row * w + column] }
        }
        XCTAssertGreaterThan(luma(cropped, row: 4, column: w / 2), 3000, "the picture reaches the top")
        XCTAssertGreaterThan(luma(cropped, row: h - 4, column: w / 2), 3000, "and the bottom")
        XCTAssertLessThan(luma(whole, row: 4, column: w / 2), 200, "uncropped, the source's own bar")
    }

    /// 16-bit RGBA, black bars above and below `picture` rows, white inside.
    private func letterboxedFrame(width: Int, height: Int, picture: Range<Int>) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_64RGBALE,
                                           attributes as CFDictionary, &created), kCVReturnSuccess)
        let buffer = try XCTUnwrap(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for row in 0..<height {
            let value: UInt16 = picture.contains(row) ? 0xFFFF : 0
            let line = (base + row * stride).assumingMemoryBound(to: UInt16.self)
            for x in 0..<width {
                line[x * 4] = value; line[x * 4 + 1] = value; line[x * 4 + 2] = value; line[x * 4 + 3] = 0xFFFF
            }
        }
        return buffer
    }
}
