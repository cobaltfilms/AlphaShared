import XCTest
import CoreVideo
@testable import AlphaSubVideo

final class ColorTaggingTests: XCTestCase {
    private func makeBuffer() -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, nil, &pb)
        return pb!
    }

    func testRetagRemoves709TagsAndSetsDisplaySpace() {
        let pb = makeBuffer()
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        ColorTagging.retag(pb, to: CGColorSpace(name: CGColorSpace.sRGB))

        XCTAssertNil(CVBufferCopyAttachment(pb, kCVImageBufferColorPrimariesKey, nil))
        XCTAssertNil(CVBufferCopyAttachment(pb, kCVImageBufferTransferFunctionKey, nil))
        XCTAssertNil(CVBufferCopyAttachment(pb, kCVImageBufferYCbCrMatrixKey, nil))
        XCTAssertNotNil(CVBufferCopyAttachment(pb, kCVImageBufferCGColorSpaceKey, nil))
    }

    func testRetagWithNilSpaceLeavesNoColorSpaceTag() {
        let pb = makeBuffer()
        ColorTagging.retag(pb, to: nil)
        XCTAssertNil(CVBufferCopyAttachment(pb, kCVImageBufferCGColorSpaceKey, nil))
    }
}
