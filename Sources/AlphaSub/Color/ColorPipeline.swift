import Foundation

// MARK: - CPU conversion engine
//
// A `ColorTransform` says what the conversion is; this says how to run it over
// a frame quickly. The two transfers become lookup tables (one entry per source
// code value, one per 1/4096th of the linear range) and the matrix becomes nine
// Floats, so the inner loop is three lookups, nine multiply-adds and three more
// lookups per pixel — the same shape as the hand-rolled loop this replaces,
// just no longer hard-coded to one source and one target.

public struct ColorPipeline: Sendable {

    /// Interleaved byte order of the 8-bit output.
    public enum PixelOrder: Sendable {
        /// B, G, R, A — `kCVPixelFormatType_32BGRA`.
        case bgra
        /// R, G, B, A — `CGImageAlphaInfo.premultipliedLast`.
        case rgba
    }

    public let transform: ColorTransform
    public let sourceBitDepth: Int
    public let targetRange: ColorRange

    /// Source code value -> linear component.
    private let decodeLUT: [Float]
    /// 8-bit target code value, indexed by `sqrt(linear) * 4096`.
    ///
    /// Indexing by linear light directly — which is what the hand-rolled
    /// converter did — puts the table's coarsest steps exactly where a pure
    /// power-law encode is steepest. At gamma 2.4 the first linear step of
    /// 1/4096 already spans eight 8-bit code values, so the shadows came out
    /// visibly banded and the GPU (which evaluates the curve directly)
    /// disagreed with the CPU by up to 7 code values. Square-rooting the index
    /// concentrates the table where the curve needs it and brings the two
    /// paths to within one code value, for the price of one hardware sqrt per
    /// channel.
    private let encodeLUT: [UInt8]
    /// The same table at the target's real bit depth, built only when that is
    /// wider than 8 — the DCDM authoring direction, where an 8-bit output
    /// would throw away four bits of the essence the encoder is about to
    /// compress.
    private let wideEncodeLUT: [UInt16]
    private let m: [Float]

    /// Bit depth of the target's code values: 12 for the DCDM, 8 for a display
    /// space, unless the caller says otherwise.
    public let targetBitDepth: Int

    public init(from source: ColorSpace,
                to target: ColorSpace,
                adaptation: ChromaticAdaptation = .bradford,
                sourceBitDepth: Int = DCDM.bitDepth,
                targetBitDepth: Int? = nil,
                targetRange: ColorRange = .full) {
        self.init(transform: ColorTransform(from: source, to: target, adaptation: adaptation),
                  sourceBitDepth: sourceBitDepth,
                  targetBitDepth: targetBitDepth,
                  targetRange: targetRange)
    }

    public init(transform: ColorTransform,
                sourceBitDepth: Int = DCDM.bitDepth,
                targetBitDepth: Int? = nil,
                targetRange: ColorRange = .full) {
        precondition((1...16).contains(sourceBitDepth), "unsupported source bit depth")
        let targetDepth = targetBitDepth ?? (transform.target.isXYZ ? DCDM.bitDepth : 8)
        precondition((1...16).contains(targetDepth), "unsupported target bit depth")
        self.transform = transform
        self.sourceBitDepth = sourceBitDepth
        self.targetBitDepth = targetDepth
        self.targetRange = targetRange

        let maximum = Double((1 << sourceBitDepth) - 1)
        let decode = transform.source.transfer
        self.decodeLUT = (0..<(1 << sourceBitDepth)).map { code in
            Float(decode.decode(Double(code) / maximum))
        }

        let encode = transform.target.transfer
        // The DCDM transfer runs to 52.37 cd/m2, not to the 48 cd/m2 of
        // reference white, and a D65 white carried without adaptation needs
        // that room: its Z is 1.089. Clamping linear light at 1.0 cut it to
        // code 3960 and turned every full white and cyan yellow (2026-10-05).
        // Every other target tops out at 1.0, so nothing changes for them.
        let top = encode == .dcdm ? DCDM.luminanceScale : 1.0
        self.linearCeiling = Float(top)
        self.inverseCeiling = Float(1.0 / top)
        let bounds = targetRange.bounds(bitDepth: 8)
        let span = bounds.high - bounds.low
        self.encodeLUT = (0...Self.encodeLUTSteps).map { step in
            let root = Double(step) / Double(Self.encodeLUTSteps)
            let encoded = encode.encode(root * root * top)
            let code = bounds.low + encoded * span
            return UInt8(max(0, min(255, code.rounded())))
        }

        if targetDepth > 8 {
            let wide = targetRange.bounds(bitDepth: targetDepth)
            let wideSpan = wide.high - wide.low
            let ceiling = Double((1 << targetDepth) - 1)
            self.wideEncodeLUT = (0...Self.encodeLUTSteps).map { step in
                let root = Double(step) / Double(Self.encodeLUTSteps)
                let encoded = encode.encode(root * root * top)
                let code = wide.low + encoded * wideSpan
                return UInt16(max(0, min(ceiling, code.rounded())))
            }
        } else {
            self.wideEncodeLUT = []
        }

        self.m = transform.matrix.values.map(Float.init)
    }

    /// Largest source code value this pipeline's LUT covers.
    public var maximumSourceCodeValue: Int { (1 << sourceBitDepth) - 1 }

    /// Largest code value this pipeline emits.
    public var maximumTargetCodeValue: Int { (1 << targetBitDepth) - 1 }

    /// Largest linear value the encode LUT covers; see `init`.
    private let linearCeiling: Float
    private let inverseCeiling: Float

    // 8192, not 4096: with the table stretched over the DCDM's headroom a
    // 4096-step table moves by more than one 12-bit code per step in the
    // highlights, which shows up as a wrong near-black channel on the way back.
    private static let encodeLUTSteps = 8192
    private static let encodeLUTScale = Float(encodeLUTSteps)

    // MARK: Planar 16-bit source -> interleaved 8-bit

    /// Converts a three-plane 16-bit source (X, Y, Z planes for a DCDM frame;
    /// R, G, B planes for an RGB source) into interleaved 8-bit pixels with an
    /// opaque alpha channel.
    ///
    /// `source` must hold at least `3 * width * height` `UInt16` samples in
    /// native byte order. Values above the source bit depth are clamped.
    public func convertPlanar(source: UnsafeRawBufferPointer,
                              width: Int,
                              height: Int,
                              into destination: UnsafeMutablePointer<UInt8>,
                              destinationStride: Int,
                              order: PixelOrder = .bgra) {
        let plane = width * height
        guard plane > 0, source.count >= 3 * plane * MemoryLayout<UInt16>.size else { return }
        let samples = source.bindMemory(to: UInt16.self)
        let ceiling = maximumSourceCodeValue
        let firstIndex = order == .bgra ? 2 : 0
        let thirdIndex = order == .bgra ? 0 : 2

        let scale = Self.encodeLUTScale
        let top = linearCeiling, inv = inverseCeiling
        decodeLUT.withUnsafeBufferPointer { decode in
        encodeLUT.withUnsafeBufferPointer { encode in
        m.withUnsafeBufferPointer { matrix in
            let m0 = matrix[0], m1 = matrix[1], m2 = matrix[2]
            let m3 = matrix[3], m4 = matrix[4], m5 = matrix[5]
            let m6 = matrix[6], m7 = matrix[7], m8 = matrix[8]
            for y in 0..<height {
                var d = y * destinationStride
                let row = y * width
                for x in 0..<width {
                    let i = row + x
                    let a = decode[min(Int(samples[i]), ceiling)]
                    let b = decode[min(Int(samples[plane + i]), ceiling)]
                    let c = decode[min(Int(samples[2 * plane + i]), ceiling)]
                    var r = m0 * a + m1 * b + m2 * c
                    var g = m3 * a + m4 * b + m5 * c
                    var bl = m6 * a + m7 * b + m8 * c
                    r = max(0, min(top, r)) * inv; g = max(0, min(top, g)) * inv; bl = max(0, min(top, bl)) * inv
                    destination[d + firstIndex] = encode[Int((r.squareRoot() * scale).rounded())]
                    destination[d + 1]          = encode[Int((g.squareRoot() * scale).rounded())]
                    destination[d + thirdIndex] = encode[Int((bl.squareRoot() * scale).rounded())]
                    destination[d + 3]          = 255
                    d += 4
                }
            }
        }}}
    }

    // MARK: Interleaved 8-bit source -> planar wide (the authoring direction)

    /// Converts interleaved 8-bit RGB into three planes of `targetBitDepth`
    /// code values — for a `.dcdmXYZ` target, exactly the X'Y'Z' 12-bit
    /// essence a JPEG 2000 encoder expects.
    ///
    /// This is the same engine running backwards: `ColorTransform` is
    /// symmetric, so the matrix already goes RGB -> XYZ with the white point
    /// adapted the other way, and only the quantisation differs. It is the
    /// direction that makes AlphaDCP an authoring tool rather than a viewer.
    ///
    /// `destination` must hold `3 * width * height` samples: the X plane,
    /// then Y, then Z (or R, G, B for an RGB target).
    public func convertToPlanar(source: UnsafePointer<UInt8>,
                                width: Int,
                                height: Int,
                                sourceStride: Int,
                                order: PixelOrder = .bgra,
                                into destination: UnsafeMutablePointer<UInt16>) {
        precondition(targetBitDepth > 8, "convertToPlanar is for wide targets; use convertPlanar")
        precondition(sourceBitDepth == 8, "interleaved sources are 8-bit")
        let plane = width * height
        guard plane > 0 else { return }
        let firstIndex = order == .bgra ? 2 : 0
        let thirdIndex = order == .bgra ? 0 : 2
        let scale = Self.encodeLUTScale
        let top = linearCeiling, inv = inverseCeiling

        decodeLUT.withUnsafeBufferPointer { decode in
        wideEncodeLUT.withUnsafeBufferPointer { encode in
        m.withUnsafeBufferPointer { matrix in
            let m0 = matrix[0], m1 = matrix[1], m2 = matrix[2]
            let m3 = matrix[3], m4 = matrix[4], m5 = matrix[5]
            let m6 = matrix[6], m7 = matrix[7], m8 = matrix[8]
            Self.inRowBands(height: height) { rows in
            for y in rows {
                var s = y * sourceStride
                let row = y * width
                for x in 0..<width {
                    let r = decode[Int(source[s + firstIndex])]
                    let g = decode[Int(source[s + 1])]
                    let b = decode[Int(source[s + thirdIndex])]
                    var a = m0 * r + m1 * g + m2 * b
                    var c = m3 * r + m4 * g + m5 * b
                    var d = m6 * r + m7 * g + m8 * b
                    a = max(0, min(top, a)) * inv; c = max(0, min(top, c)) * inv; d = max(0, min(top, d)) * inv
                    let i = row + x
                    destination[i]                 = encode[Int((a.squareRoot() * scale).rounded())]
                    destination[plane + i]         = encode[Int((c.squareRoot() * scale).rounded())]
                    destination[2 * plane + i]     = encode[Int((d.squareRoot() * scale).rounded())]
                    s += 4
                }
            }
            }
        }}}
    }

    // MARK: Interleaved 16-bit source -> planar wide

    /// The same authoring conversion from a WIDE interleaved source: four
    /// 16-bit components per pixel, `sourceBitDepth` significant bits each.
    ///
    /// This exists because the 8-bit entry point above quietly caps a DCP's
    /// quality at its source. Mastering material is 10-bit or better, the
    /// DCDM is 12, and routing a ProRes through an 8-bit buffer on the way to
    /// a 12-bit essence throws away the very headroom the format was chosen
    /// for — visibly, as banding in a slow gradient, which is exactly where a
    /// projector is least forgiving.
    ///
    /// `source` is `sourceStride` BYTES per row of `UInt16` components in
    /// R, G, B, A order (`kCVPixelFormatType_64RGBALE`), and `destination`
    /// holds `3 * width * height` samples: X plane, then Y, then Z.
    public func convertToPlanar(source: UnsafePointer<UInt16>,
                                width: Int,
                                height: Int,
                                sourceStride: Int,
                                componentsPerPixel: Int = 4,
                                into destination: UnsafeMutablePointer<UInt16>) {
        precondition(targetBitDepth > 8, "convertToPlanar is for wide targets; use convertPlanar")
        precondition(componentsPerPixel >= 3, "need at least three components")
        let plane = width * height
        guard plane > 0 else { return }
        let ceiling = maximumSourceCodeValue
        let strideInSamples = sourceStride / MemoryLayout<UInt16>.size
        let scale = Self.encodeLUTScale
        let top = linearCeiling, inv = inverseCeiling

        decodeLUT.withUnsafeBufferPointer { decode in
        wideEncodeLUT.withUnsafeBufferPointer { encode in
        m.withUnsafeBufferPointer { matrix in
            let m0 = matrix[0], m1 = matrix[1], m2 = matrix[2]
            let m3 = matrix[3], m4 = matrix[4], m5 = matrix[5]
            let m6 = matrix[6], m7 = matrix[7], m8 = matrix[8]
            Self.inRowBands(height: height) { rows in
            for y in rows {
                var s = y * strideInSamples
                let row = y * width
                for x in 0..<width {
                    let r = decode[min(Int(source[s]), ceiling)]
                    let g = decode[min(Int(source[s + 1]), ceiling)]
                    let b = decode[min(Int(source[s + 2]), ceiling)]
                    var a = m0 * r + m1 * g + m2 * b
                    var c = m3 * r + m4 * g + m5 * b
                    var d = m6 * r + m7 * g + m8 * b
                    a = max(0, min(top, a)) * inv; c = max(0, min(top, c)) * inv; d = max(0, min(top, d)) * inv
                    let i = row + x
                    destination[i]             = encode[Int((a.squareRoot() * scale).rounded())]
                    destination[plane + i]     = encode[Int((c.squareRoot() * scale).rounded())]
                    destination[2 * plane + i] = encode[Int((d.squareRoot() * scale).rounded())]
                    s += componentsPerPixel
                }
            }
            }
        }}}
    }

    // MARK: Row bands

    /// Runs `body` over `0..<height` split into contiguous bands, in
    /// parallel. Each row is independent and every band writes its own rows
    /// of the destination, so the result is identical to one pass.
    ///
    /// The authoring conversion was one thread feeding a dozen encoder
    /// threads: fine at 1080p, a ceiling for a 4K master (2026-10-05). A band
    /// is at least 64 rows so a small frame is not cut finer than the
    /// dispatch costs.
    static func inRowBands(height: Int, _ body: (Range<Int>) -> Void) {
        let bands = max(1, min(ProcessInfo.processInfo.activeProcessorCount, height / 64))
        guard bands > 1 else { body(0..<height); return }
        withoutActuallyEscaping(body) { body in
            DispatchQueue.concurrentPerform(iterations: bands) { band in
                body((band * height / bands)..<((band + 1) * height / bands))
            }
        }
    }

    // MARK: Scalar

    /// Single-pixel conversion through the same LUTs the frame loop uses, for
    /// tests and for spot checks against reference values.
    public func convert(codeValues: (Int, Int, Int)) -> (UInt8, UInt8, UInt8) {
        let ceiling = maximumSourceCodeValue
        let a = decodeLUT[min(max(codeValues.0, 0), ceiling)]
        let b = decodeLUT[min(max(codeValues.1, 0), ceiling)]
        let c = decodeLUT[min(max(codeValues.2, 0), ceiling)]
        var r = m[0] * a + m[1] * b + m[2] * c
        var g = m[3] * a + m[4] * b + m[5] * c
        var bl = m[6] * a + m[7] * b + m[8] * c
        let top = linearCeiling, inv = inverseCeiling
        r = max(0, min(top, r)) * inv; g = max(0, min(top, g)) * inv; bl = max(0, min(top, bl)) * inv
        let scale = Self.encodeLUTScale
        return (encodeLUT[Int((r.squareRoot() * scale).rounded())],
                encodeLUT[Int((g.squareRoot() * scale).rounded())],
                encodeLUT[Int((bl.squareRoot() * scale).rounded())])
    }

    /// The same, quantised to `targetBitDepth` instead of 8 — the authoring
    /// direction's scalar form.
    public func convertWide(codeValues: (Int, Int, Int)) -> (UInt16, UInt16, UInt16) {
        precondition(targetBitDepth > 8, "convertWide is for wide targets; use convert")
        let ceiling = maximumSourceCodeValue
        let a = decodeLUT[min(max(codeValues.0, 0), ceiling)]
        let b = decodeLUT[min(max(codeValues.1, 0), ceiling)]
        let c = decodeLUT[min(max(codeValues.2, 0), ceiling)]
        var x = m[0] * a + m[1] * b + m[2] * c
        var y = m[3] * a + m[4] * b + m[5] * c
        var z = m[6] * a + m[7] * b + m[8] * c
        let top = linearCeiling, inv = inverseCeiling
        x = max(0, min(top, x)) * inv; y = max(0, min(top, y)) * inv; z = max(0, min(top, z)) * inv
        let scale = Self.encodeLUTScale
        return (wideEncodeLUT[Int((x.squareRoot() * scale).rounded())],
                wideEncodeLUT[Int((y.squareRoot() * scale).rounded())],
                wideEncodeLUT[Int((z.squareRoot() * scale).rounded())])
    }
}
