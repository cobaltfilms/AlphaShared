import CoreVideo

/// Retags pixel buffers so ColorSync's display transform becomes an identity.
/// Pixel data is never touched.
public enum ColorTagging {
    public static func retag(_ pixelBuffer: CVPixelBuffer, to displaySpace: CGColorSpace?) {
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey)
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey)
        CVBufferRemoveAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey)
        if let space = displaySpace {
            CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey,
                                  space, .shouldPropagate)
        }
    }
}
