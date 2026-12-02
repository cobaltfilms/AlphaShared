import Foundation
import AlphaSubCore
import AlphaSubJ2K
import ASDCPBridge

// MARK: - Wrapping JPEG2000 codestreams into a 429-4 picture track file
//
// The counterpart to `SMPTEMXFWriter.rewrap` for essence that has never been
// in an MXF: a directory of `.j2c` files coming off the encoder, going into
// the picture track file a CPL will reference.
//
// The frame list travels through a manifest FILE rather than an argument
// array. A feature at 24 fps is around 170,000 frames, and an argv is not
// where that belongs — nor is a Swift array of C strings the bridge would
// have to keep alive across the whole write.

extension SMPTEMXFWriter {

    /// What the picture claims to be, once wrapped.
    public enum PictureColor: Int, Sendable, CaseIterable {
        /// ST 428-1 X'Y'Z' — the only DCI-legal answer for a distribution DCP.
        case dcdmXYZ = 0
        case rec709 = 1
        case p3D65 = 2
        case rec2020 = 3
        /// Write no colour labels. For a source whose primaries are genuinely
        /// unknown — saying nothing beats saying something wrong.
        case unlabelled = 4
    }

    /// Wraps `frames` — JPEG2000 codestreams, in presentation order — into a
    /// picture track file at `outputURL`.
    ///
    /// Every codestream must share the first one's geometry and coding style;
    /// asdcplib is asked to be pedantic about it, because a sequence that
    /// changes shape halfway through wraps without complaint and then fails
    /// in a projector.
    ///
    /// `progress` returns false to cancel.
    public static func writePicture(frames: [URL],
                                    editRateNum: Int,
                                    editRateDen: Int = 1,
                                    assetUUID: UUID,
                                    interOpLabels: Bool,
                                    color: PictureColor = .dcdmXYZ,
                                    crypto: Crypto? = nil,
                                    to outputURL: URL,
                                    progress: @escaping (Int, Int) -> Bool) throws {
        guard !frames.isEmpty else {
            throw MXFError.writeFailed(String(localized: "There are no frames to wrap."))
        }
        try? FileManager.default.removeItem(at: outputURL)

        let manifest = FileManager.default.temporaryDirectory
            .appendingPathComponent("alphadcp-frames-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: manifest) }
        // One path per line, so a path containing one would silently split
        // into two frames that do not exist. macOS allows it; say so instead
        // of writing a manifest that means something else.
        if let offender = frames.first(where: { $0.path.contains("\n") || $0.path.contains("\r") }) {
            throw MXFError.writeFailed(String(localized:
                "A frame's path contains a line break, which the frame list can't carry: \(offender.lastPathComponent)"))
        }
        let body = frames.map(\.path).joined(separator: "\n") + "\n"
        try body.write(to: manifest, atomically: true, encoding: .utf8)

        var err = [CChar](repeating: 0, count: 512)

        final class Box { let cb: (Int, Int) -> Bool; init(_ cb: @escaping (Int, Int) -> Bool) { self.cb = cb } }
        let box = Box(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }

        let status = manifest.path.withCString { manifestC in
            outputURL.path.withCString { outC in
                assetUUID.uuidString.lowercased().withCString { uuidC in
                    withCrypto(crypto) { cryptoPtr in
                        var info = ASDCPBPictureInfo()
                        info.editRateNum = Int32(editRateNum)
                        info.editRateDen = Int32(editRateDen)
                        info.assetUUID = uuidC
                        info.useInterOpLabels = interOpLabels ? 1 : 0
                        info.colorSpace = Int32(color.rawValue)
                        return asdcpb_write_jp2k(manifestC, outC, info, cryptoPtr,
                                                 { rawCtx, frame, total in
                                                     guard let rawCtx else { return 0 }
                                                     let box = Unmanaged<Box>.fromOpaque(rawCtx).takeUnretainedValue()
                                                     return box.cb(Int(frame), Int(total)) ? 0 : 1
                                                 }, ctx,
                                                 &err, 512)
                    }
                }
            }
        }
        if status == 2 { throw MXFError.writeFailed(String(localized: "Wrapping cancelled.")) }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
    }
}
