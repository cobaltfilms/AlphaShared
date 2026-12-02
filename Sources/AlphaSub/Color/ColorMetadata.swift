import Foundation
import CoreGraphics
import CoreVideo

// MARK: - Platform representations of a ColorSpace
//
// Converting the pixels is only half the job: the buffer, the CIContext and the
// output file all have to be *told* what the pixels now are, or ColorSync
// applies a second transform on top and the picture shifts again. This file is
// the single place that answers "what is this space called to CoreGraphics /
// CoreVideo / AVFoundation".

extension ColorSpace {

    /// CoreGraphics representation, for tagging pixel buffers and CGImages.
    /// nil for `dcdmXYZ`: gamma-2.6-encoded X'Y'Z' has no CGColorSpace that
    /// would make ColorSync's transform correct, and tagging it wrong is worse
    /// than not tagging it.
    public var cgColorSpace: CGColorSpace? {
        switch self {
        case .sRGB:
            return CGColorSpace(name: CGColorSpace.sRGB)
        case .p3D65:
            return CGColorSpace(name: CGColorSpace.displayP3)
        case .p3D65Gamma26:
            // CoreGraphics has no named P3-D65 at 2.6; Display P3's constant
            // would be the wrong curve.
            return Self.calibrated(primaries: .p3D65, gamma: 2.6)
                ?? CGColorSpace(name: CGColorSpace.displayP3)
        case .dciP3:
            return CGColorSpace(name: CGColorSpace.dcip3)
        case .rec709:
            return Self.calibrated(primaries: .rec709, gamma: 2.4)
                ?? CGColorSpace(name: CGColorSpace.itur_709)
        case .rec709Gamma22:
            return Self.calibrated(primaries: .rec709, gamma: 2.2)
                ?? CGColorSpace(name: CGColorSpace.itur_709)
        case .dcdmXYZ:
            return nil
        }
    }

    /// Builds a calibrated RGB space from chromaticities and a pure gamma —
    /// the only way to name BT.1886 (gamma 2.4) and gamma 2.2 variants, which
    /// CoreGraphics has no constant for.
    ///
    /// `CGColorSpace(calibratedRGBWhitePoint:...)` wants the RGB->XYZ matrix
    /// **column-major**, each primary's (X,Y,Z) contiguous. Passing it
    /// row-major builds a wrong space and tints the whole picture; the
    /// DeckLink bridge shipped that bug once already.
    static func calibrated(primaries: ColorPrimaries, gamma: CGFloat) -> CGColorSpace? {
        let m = primaries.rgbToXYZ
        let matrix: [CGFloat] = [
            CGFloat(m[0, 0]), CGFloat(m[1, 0]), CGFloat(m[2, 0]),
            CGFloat(m[0, 1]), CGFloat(m[1, 1]), CGFloat(m[2, 1]),
            CGFloat(m[0, 2]), CGFloat(m[1, 2]), CGFloat(m[2, 2]),
        ]
        let white = primaries.white
        let whitePoint: [CGFloat] = [CGFloat(white.X), CGFloat(white.Y), CGFloat(white.Z)]
        let blackPoint: [CGFloat] = [0, 0, 0]
        let gammas: [CGFloat] = [gamma, gamma, gamma]
        return CGColorSpace(calibratedRGBWhitePoint: whitePoint,
                            blackPoint: blackPoint,
                            gamma: gammas,
                            matrix: matrix)
    }

    /// Tags a converted buffer with this space so ColorSync's display
    /// transform is correct. The pixels are already in this space by the time
    /// this is called — the tag stops the system guessing (and guessing
    /// "device RGB", which oversaturates everything on a wide-gamut display).
    ///
    /// The per-component attachments are removed first: leaving a stale
    /// primaries/transfer/matrix triple next to a CGColorSpace makes the two
    /// descriptions disagree, and which one wins is not something to rely on.
    public func tag(_ pixelBuffer: CVPixelBuffer) {
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey)
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey)
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey)
        if let space = cgColorSpace {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey,
                                  space, .shouldPropagate)
        }
    }

    /// CoreVideo / AVFoundation attachment values for this space.
    ///
    /// AVFoundation's accepted tag vocabulary is narrower than the set of
    /// spaces we can produce: there is no writer tag for the sRGB piecewise
    /// transfer, for pure gamma 2.2, or for DCI white, so those map to their
    /// nearest legal neighbour. The tags are descriptive metadata — the pixels
    /// are already correct by the time they are written.
    public var videoTags: (primaries: String, transfer: String, matrix: String) {
        let ycbcr = kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
        switch self {
        case .sRGB, .rec709, .rec709Gamma22:
            return (kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
                    kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                    ycbcr)
        case .dciP3, .p3D65, .p3D65Gamma26:
            return (kCVImageBufferColorPrimaries_P3_D65 as String,
                    kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                    ycbcr)
        case .dcdmXYZ:
            return (kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
                    kCVImageBufferTransferFunction_SMPTE_ST_428_1 as String,
                    ycbcr)
        }
    }
}
