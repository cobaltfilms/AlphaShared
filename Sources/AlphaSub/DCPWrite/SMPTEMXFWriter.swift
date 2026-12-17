import Foundation
import AlphaSubCore
import AlphaSubDCPRead
import ASDCPBridge

// MARK: - Swift face of the asdcplib bridge
//
// SMPTE 429-5 timed-text MXF (the 428-7 subtitle XML + fonts inside one
// MXF) and 429-3 PCM silence — the two writers phase 5a needs. Encryption
// contexts arrive with 5b.

public enum SMPTEMXFWriter {

    public enum MXFError: LocalizedError {
        case writeFailed(String)
        public var errorDescription: String? {
            switch self {
            case .writeFailed(let m):
                return String(localized: "MXF writing failed: \(m)")
            }
        }
    }

    /// AES-128 content key + identifiers for one encrypted asset.
    public struct Crypto: Sendable {
        public var keyHex: String       // 32 hex chars
        public var keyID: UUID
        public var contextID: UUID
        public init(keyHex: String, keyID: UUID = UUID(), contextID: UUID = UUID()) {
            self.keyHex = keyHex
            self.keyID = keyID
            self.contextID = contextID
        }
        /// A fresh random content key + identifiers.
        public static func random() -> Crypto {
            var buf = [CChar](repeating: 0, count: 33)
            _ = asdcpb_random_key_hex(&buf, 33)
            return Crypto(keyHex: String(cString: buf))
        }
    }

    internal static func withCrypto<T>(_ crypto: Crypto?,
                                      _ body: (UnsafePointer<ASDCPBCrypto>?) throws -> T) rethrows -> T {
        guard let crypto else { return try body(nil) }
        return try crypto.keyHex.withCString { keyC in
            try crypto.keyID.uuidString.lowercased().withCString { keyIdC in
                try crypto.contextID.uuidString.lowercased().withCString { ctxC in
                    var c = ASDCPBCrypto(keyHex: keyC, keyIdUUID: keyIdC, contextIdUUID: ctxC)
                    return try withUnsafePointer(to: &c) { try body($0) }
                }
            }
        }
    }

    public struct FontResource {
        public var uuid: UUID          // must match the XML's LoadFont URN
        public var fileURL: URL
        public var isPNG: Bool
        public init(uuid: UUID, fileURL: URL, isPNG: Bool = false) {
            self.uuid = uuid
            self.fileURL = fileURL
            self.isPNG = isPNG
        }
    }

    /// Wraps a 428-7 subtitle XML (+ font resources) into a 429-5 MXF.
    /// `assetUUID` is the MXF track-file id (what the CPL/PKL/ASSETMAP
    /// reference). `resourceUUID` is the timed-text document's ResourceID in
    /// the descriptor — it must equal the XML's <Id> (ST 429-5) and DIFFER
    /// from `assetUUID` (identical values trip ClairMeta's Dolby pre-2.8.18
    /// warning). nil = same as `assetUUID` (legacy behavior).
    public static func writeTimedText(xml: Data,
                                      assetUUID: UUID,
                                      resourceUUID: UUID? = nil,
                                      editRateNum: Int, editRateDen: Int = 1,
                                      containerDuration: Int,
                                      namespaceName: String,
                                      languageTag: String,
                                      fonts: [FontResource],
                                      crypto: Crypto? = nil,
                              mcaConfig: String? = nil,
                                      to outputURL: URL) throws {
        guard let xmlString = String(data: xml, encoding: .utf8) else {
            throw MXFError.writeFailed("subtitle XML is not UTF-8")
        }
        // asdcplib refuses to overwrite.
        try? FileManager.default.removeItem(at: outputURL)

        var err = [CChar](repeating: 0, count: 512)
        let uuidStr = assetUUID.uuidString.lowercased()
        let resourceUUIDStr = (resourceUUID ?? assetUUID).uuidString.lowercased()
        let fontUUIDs = fonts.map { $0.uuid.uuidString.lowercased() }
        let fontPaths = fonts.map { $0.fileURL.path }

        var ancillaries: [ASDCPBAncillary] = []
        // Keep the C strings alive across the call.
        let cUUIDs = fontUUIDs.map { strdup($0) }
        let cPaths = fontPaths.map { strdup($0) }
        defer { (cUUIDs + cPaths).forEach { free($0) } }
        for i in fonts.indices {
            ancillaries.append(ASDCPBAncillary(uuid: cUUIDs[i], path: cPaths[i],
                                               isPNG: fonts[i].isPNG ? 1 : 0))
        }

        let status = uuidStr.withCString { uuidC in
            resourceUUIDStr.withCString { resC in
                namespaceName.withCString { nsC in
                    languageTag.withCString { langC in
                        xmlString.withCString { xmlC in
                            outputURL.path.withCString { outC in
                                var info = ASDCPBTimedTextInfo(
                                    editRateNum: Int32(editRateNum),
                                    editRateDen: Int32(editRateDen),
                                    containerDuration: UInt32(containerDuration),
                                    assetUUID: uuidC,
                                    namespaceName: nsC,
                                    languageTag: langC,
                                    resourceUUID: resC)
                                return ancillaries.withUnsafeBufferPointer { buf in
                                    withCrypto(crypto) { cryptoPtr in
                                        asdcpb_write_timed_text(xmlC, info,
                                                                buf.baseAddress, Int32(fonts.count),
                                                                outC, cryptoPtr, &err, 512)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        guard status == 0 else {
            throw MXFError.writeFailed(String(cString: err))
        }
    }

    /// The NamespaceName recorded in a 429-5 timed-text MXF descriptor. Strict
    /// players (EasyDCP) reject a package when it doesn't match the XML's own
    /// root namespace.
    public static func readTimedTextNamespace(_ url: URL) throws -> String {
        var ns = [CChar](repeating: 0, count: 512)
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { inC in
            asdcpb_read_timed_text_namespace(inC, &ns, 512, &err, 512)
        }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        return String(cString: ns)
    }

    /// The ancillary resources (fonts, PNGs) of a plaintext 429-5 timed-text
    /// MXF, keyed by the AncillaryResourceID the document references them by.
    /// Read through asdcplib's own reader, so each ID resolves the way a
    /// player resolves it rather than by file order. Throws when any ID is
    /// not in the file.
    public static func readTimedTextResources(_ url: URL, ids: [UUID], scratch: URL) throws -> [UUID: Data] {
        guard !ids.isEmpty else { return [:] }
        let dir = scratch.appendingPathComponent("ttres-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var err = [CChar](repeating: 0, count: 512)
        let csv = ids.map { $0.uuidString.lowercased() }.joined(separator: ",")
        let status = url.path.withCString { inC in
            csv.withCString { idsC in
                dir.path.withCString { dirC in
                    asdcpb_extract_timed_text_resources(inC, idsC, dirC, &err, 512)
                }
            }
        }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        var out: [UUID: Data] = [:]
        for id in ids {
            let hex = id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
            out[id] = try Data(contentsOf: dir.appendingPathComponent(hex))
        }
        return out
    }

    /// Rewraps a JPEG2000 or PCM track file into a fresh MXF container with
    /// the given new asset UUID — byte-identical essence, new metadata.
    /// The progress closure returns false to cancel.
    /// `mcaConfig` — an ST 377-4 MCA configuration string ("51(L,R,C,LFE,Ls,Rs)").
    /// PCM only, ignored for picture. When given, the file signals
    /// ChannelAssignment = Configuration 4 and carries the matching
    /// sub-descriptors, which RDD 52 §10.3 requires together.
    /// Passes an optional Swift string to C as a real null pointer when nil.
    /// An empty C string would read as "label with nothing", which the bridge
    /// deliberately distinguishes from "do not label".
    private static func withOptionalCString<R>(_ s: String?,
                                               _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let s else { return body(nil) }
        return s.withCString { body($0) }
    }

    /// A sound MXF's layout. Nil when the file is not readable PCM.
    public struct PCMLayout: Sendable, Equatable {
        public var channelCount: Int
        public var bitsPerSample: Int
        public var sampleRateHz: Int
        public var totalSamples: Int
        public var durationSeconds: Double {
            sampleRateHz > 0 ? Double(totalSamples) / Double(sampleRateHz) : 0
        }
    }

    /// Read a sound MXF's channel layout, so an import can route every channel
    /// it contains instead of asking the operator to name them one at a time.
    public static func probePCM(_ url: URL) -> PCMLayout? {
        var channels: Int32 = 0, bits: Int32 = 0, rate: Int32 = 0
        var samples: Int64 = 0
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString {
            asdcpb_probe_pcm($0, &channels, &bits, &rate, &samples, &err, 512)
        }
        guard status == 0, channels > 0 else { return nil }
        return PCMLayout(channelCount: Int(channels), bitsPerSample: Int(bits),
                         sampleRateHz: Int(rate), totalSamples: Int(samples))
    }

    /// Unwraps a sound MXF into one mono WAV per channel, in channel order,
    /// named `<prefix>-ch<N>.wav` in `directory`, at the file's own rate and
    /// width.
    ///
    /// The routed writer reads WAVs only, so a sound track file taken from an
    /// existing DCP goes through here before it can be routed — without it the
    /// export stopped with "could not be read as a WAV". One file per channel
    /// because a WAV's sizes are 32-bit: a 16-channel hour does not fit in one.
    /// An encrypted file needs `sourceKeyHex`.
    public static func unwrapPCMChannels(_ source: URL, into directory: URL, prefix: String,
                                         sourceKeyHex: String? = nil,
                                         progress: @escaping (Int, Int) -> Bool = { _, _ in true })
        throws -> [URL] {
        guard let layout = probePCM(source), layout.channelCount > 0 else {
            throw MXFError.writeFailed(String(localized: "Not a readable PCM MXF."))
        }
        let outputs = (1...layout.channelCount).map {
            directory.appendingPathComponent("\(prefix)-ch\($0).wav")
        }
        var err = [CChar](repeating: 0, count: 512)

        final class Box { let cb: (Int, Int) -> Bool; init(_ cb: @escaping (Int, Int) -> Bool) { self.cb = cb } }
        let box = Box(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }

        let cPaths = outputs.map { strdup($0.path) }
        defer { cPaths.forEach { free($0) } }
        let status = cPaths.map { UnsafePointer($0) }.withUnsafeBufferPointer { paths in
            source.path.withCString { inC in
                withOptionalCString(sourceKeyHex) { keyC in
                    asdcpb_unwrap_pcm_channels(inC, paths.baseAddress, Int32(paths.count), keyC,
                                               { rawCtx, frame, total in
                                                   guard let rawCtx else { return 0 }
                                                   let box = Unmanaged<Box>.fromOpaque(rawCtx).takeUnretainedValue()
                                                   return box.cb(Int(frame), Int(total)) ? 0 : 1
                                               }, ctx, &err, 512)
                }
            }
        }
        guard status == 0 else {
            outputs.forEach { try? FileManager.default.removeItem(at: $0) }
            if status == 2 { throw CancellationError() }
            throw MXFError.writeFailed(String(cString: err))
        }
        return outputs
    }

    /// One edit unit of PCM essence, as 24-bit signed samples per container
    /// channel: `samples[channel][sampleIndex]`. Plaintext files only.
    ///
    /// Reading the samples back is the only way to prove a routing landed
    /// where it was told to — the descriptor states a channel count and says
    /// nothing about which channel carries what.
    public static func readPCMFrame(_ url: URL, frameIndex: Int = 0) throws -> [[Int32]] {
        guard let layout = probePCM(url), layout.channelCount > 0 else {
            throw MXFError.writeFailed(String(localized: "Not a readable PCM MXF."))
        }
        var buffer = [UInt8](repeating: 0, count: 4 * 1024 * 1024)
        var bytes: Int32 = 0
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { pathC in
            buffer.withUnsafeMutableBufferPointer { buf in
                asdcpb_read_pcm_frame(pathC, UInt32(frameIndex),
                                      buf.baseAddress, Int32(buf.count), &bytes, &err, 512)
            }
        }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }

        let bytesPerSample = layout.bitsPerSample / 8
        let blockAlign = bytesPerSample * layout.channelCount
        guard blockAlign > 0 else { return [] }
        let sampleCount = Int(bytes) / blockAlign
        var channels = [[Int32]](repeating: [Int32](repeating: 0, count: sampleCount),
                                 count: layout.channelCount)
        for sample in 0..<sampleCount {
            for channel in 0..<layout.channelCount {
                let offset = sample * blockAlign + channel * bytesPerSample
                // Little-endian, sign-extended from the container's width.
                var value: Int32 = 0
                for byte in 0..<bytesPerSample {
                    value |= Int32(buffer[offset + byte]) << (8 * byte)
                }
                let signBit: Int32 = 1 << (8 * bytesPerSample - 1)
                if value & signBit != 0 { value -= signBit << 1 }
                channels[channel][sample] = value
            }
        }
        return channels
    }

    /// Rewrap a sound MXF into a wider channel container, source channels in
    /// slots 1..n and the rest silent.
    ///
    /// RDD 52 §10.3.1 Table 3 is a fixed 16-slot map: a conformant Bv2.1 sound
    /// track file has 16 channels whatever the mix uses. Relabelling a
    /// 6-channel file in place leaves it non-conformant because the CONTAINER
    /// is the wrong width — which is why easyDCP was the only route from a
    /// SMPTE 429 DCP to Bv2.1.
    @discardableResult
    public static func relayChannels(source: URL, to outputURL: URL,
                                     newAssetUUID: UUID,
                                     targetChannels: Int,
                                     interOpLabels: Bool,
                                     crypto: Crypto? = nil,
                                     sourceKeyHex: String? = nil,
                                     mcaConfig: String? = nil,
                                     progress: @escaping (Int, Int) -> Bool) throws -> String? {
        try? FileManager.default.removeItem(at: outputURL)
        var err = [CChar](repeating: 0, count: 512)
        var mcaXML = [CChar](repeating: 0, count: 65536)

        final class Box { let cb: (Int, Int) -> Bool; init(_ cb: @escaping (Int, Int) -> Bool) { self.cb = cb } }
        let box = Box(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }

        let status = source.path.withCString { inC in
            outputURL.path.withCString { outC in
                newAssetUUID.uuidString.lowercased().withCString { uuidC in
                    withCrypto(crypto) { cryptoPtr in
                        withOptionalCString(sourceKeyHex) { srcKeyC in
                        withOptionalCString(mcaConfig) { mcaC in
                            asdcpb_relay_pcm_channels(inC, outC, uuidC,
                                                      Int32(targetChannels),
                                                      interOpLabels ? 1 : 0,
                                                      cryptoPtr, srcKeyC, mcaC,
                                                      &mcaXML, 65536,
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
            }
        }
        if status == 2 { throw MXFError.writeFailed(String(localized: "Rewrap cancelled.")) }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        let mirror = String(cString: mcaXML)
        return mirror.isEmpty ? nil : mirror
    }

    /// `channelConfig` — an explicit ST 429-2 channel assignment for PCM
    /// essence, used when `mcaConfig` is nil. Nil keeps whatever the source
    /// declared, falling back to the configuration its channel count implies.
    public static func rewrap(source: URL, to outputURL: URL,
                              newAssetUUID: UUID,
                              interOpLabels: Bool,
                              crypto: Crypto? = nil,
                              /// The SOURCE file's content key, when the file
                              /// being rewrapped is itself encrypted. Without
                              /// it the reader returns ciphertext and the
                              /// rewrap fails on a buffer sized for plaintext.
                              sourceKeyHex: String? = nil,
                              mcaConfig: String? = nil,
                              channelConfig: DCPChannelAssignmentConfig? = nil,
                              progress: @escaping (Int, Int) -> Bool) throws -> String? {
        try? FileManager.default.removeItem(at: outputURL)
        var err = [CChar](repeating: 0, count: 512)
        // Room for a 16-channel layout: ~600 bytes per sub-descriptor.
        var mcaXML = [CChar](repeating: 0, count: 32768)

        final class Box { let cb: (Int, Int) -> Bool; init(_ cb: @escaping (Int, Int) -> Bool) { self.cb = cb } }
        let box = Box(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }

        let status = source.path.withCString { inC in
            outputURL.path.withCString { outC in
                newAssetUUID.uuidString.lowercased().withCString { uuidC in
                    withCrypto(crypto) { cryptoPtr in
                    withOptionalCString(sourceKeyHex) { srcKeyC in
                    withOptionalCString(mcaConfig) { mcaC in
                    asdcpb_rewrap_mxf(inC, outC, uuidC,
                                      interOpLabels ? 1 : 0,
                                      cryptoPtr, srcKeyC, mcaC,
                                      Int32(channelConfig?.rawValue ?? 0),
                                      &mcaXML, 32768,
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
            }
        }
        if status == 2 { throw MXFError.writeFailed(String(localized: "Rewrap cancelled.")) }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        let mirror = String(cString: mcaXML)
        return mirror.isEmpty ? nil : mirror
    }

    /// Writes a 429-3 PCM MXF of digital silence.
    public static func writeSilence(channels: Int,
                                    editRateNum: Int, editRateDen: Int = 1,
                                    durationFrames: Int,
                                    interOpLabels: Bool,
                                    assetUUID: UUID,
                                    crypto: Crypto? = nil,
                                    mcaConfig: String? = nil,
                                    channelConfig: DCPChannelAssignmentConfig? = nil,
                                    to outputURL: URL) throws -> String? {
        try? FileManager.default.removeItem(at: outputURL)
        var err = [CChar](repeating: 0, count: 512)
        var mcaXML = [CChar](repeating: 0, count: 32768)
        let status = outputURL.path.withCString { outC in
            assetUUID.uuidString.lowercased().withCString { uuidC in
                withCrypto(crypto) { cryptoPtr in
                    withOptionalCString(mcaConfig) { mcaC in
                        asdcpb_write_pcm_silence(outC, uuidC, Int32(channels),
                                                 Int32(editRateNum), Int32(editRateDen),
                                                 UInt32(durationFrames),
                                                 interOpLabels ? 1 : 0,
                                                 cryptoPtr, mcaC,
                                                 Int32(channelConfig?.rawValue ?? 0),
                                                 &mcaXML, 32768, &err, 512)
                    }
                }
            }
        }
        guard status == 0 else {
            throw MXFError.writeFailed(String(cString: err))
        }
        let mirror = String(cString: mcaXML)
        return mirror.isEmpty ? nil : mirror
    }

    // MARK: - Routed sound

    /// One container channel of a routed sound MXF, in container order.
    ///
    /// `sourcePath` nil means digital silence — an unassigned slot, or one
    /// RDD 52 §10.3.1 requires to be silent. The order of the array IS the
    /// channel order of the file; whoever builds it owns the layout.
    public struct RoutedChannel: Sendable, Equatable {
        public var sourcePath: String?
        /// 1-based channel within that WAV.
        public var channelInFile: Int

        public init(sourcePath: String?, channelInFile: Int = 1) {
            self.sourcePath = sourcePath
            self.channelInFile = channelInFile
        }

        public static let silence = RoutedChannel(sourcePath: nil)
    }

    /// Writes a 429-3 PCM MXF from routed WAV sources.
    ///
    /// `sourceOffsetFrames` skips that many edit units into every source, so a
    /// multi-reel composition can cut one continuous mix into consecutive
    /// reels: reel *n* starts where reels 1…n−1 ended.
    ///
    /// Sources must be 48 kHz integer PCM at 16 or 24 bits — `RoutedSourcePrep`
    /// converts anything else before this is called, so a failure here is a
    /// real problem with the file rather than a format this app declines to
    /// handle.
    @discardableResult
    public static func writeRoutedSound(channels: [RoutedChannel],
                                        editRateNum: Int, editRateDen: Int = 1,
                                        durationFrames: Int,
                                        sourceOffsetFrames: Int = 0,
                                        interOpLabels: Bool,
                                        assetUUID: UUID,
                                        crypto: Crypto? = nil,
                                        mcaConfig: String? = nil,
                                        channelConfig: DCPChannelAssignmentConfig? = nil,
                                        to outputURL: URL,
                                        progress: @escaping (Int, Int) -> Bool = { _, _ in true })
        throws -> String? {
        guard !channels.isEmpty else {
            throw MXFError.writeFailed(String(localized: "The routing describes no channels."))
        }
        try? FileManager.default.removeItem(at: outputURL)
        var err = [CChar](repeating: 0, count: 512)
        var mcaXML = [CChar](repeating: 0, count: 65536)

        final class Box { let cb: (Int, Int) -> Bool; init(_ cb: @escaping (Int, Int) -> Bool) { self.cb = cb } }
        let box = Box(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<Box>.fromOpaque(ctx).release() }

        // Every path must stay valid for the whole call, and the channel count
        // is not known at compile time — so nested `withCString` closures are
        // not an option and a pointer taken from a per-path closure would not
        // outlive it. One contiguous buffer of NUL-terminated strings, and
        // offsets into it, is the only shape that is actually guaranteed.
        var blob: [CChar] = []
        var offsets: [Int?] = []
        offsets.reserveCapacity(channels.count)
        for channel in channels {
            guard let path = channel.sourcePath, !path.isEmpty else {
                offsets.append(nil)
                continue
            }
            offsets.append(blob.count)
            blob.append(contentsOf: path.utf8CString)
        }

        let status: Int32 = blob.withUnsafeBufferPointer { blobPtr -> Int32 in
            let base = blobPtr.baseAddress
            let descriptors: [ASDCPBRoutedChannel] = channels.enumerated().map { index, channel in
                ASDCPBRoutedChannel(wavPath: offsets[index].flatMap { base?.advanced(by: $0) },
                                    channelInFile: Int32(channel.channelInFile))
            }
            return descriptors.withUnsafeBufferPointer { channelPtr -> Int32 in
                outputURL.path.withCString { outC in
                    assetUUID.uuidString.lowercased().withCString { uuidC in
                        withCrypto(crypto) { cryptoPtr in
                            withOptionalCString(mcaConfig) { mcaC in
                                asdcpb_write_pcm_routed(outC, uuidC,
                                                        channelPtr.baseAddress,
                                                        Int32(channels.count),
                                                        Int32(editRateNum), Int32(editRateDen),
                                                        UInt32(durationFrames),
                                                        UInt32(sourceOffsetFrames),
                                                        interOpLabels ? 1 : 0,
                                                        cryptoPtr, mcaC,
                                                        Int32(channelConfig?.rawValue ?? 0),
                                                        &mcaXML, 65536,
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
            }
        }

        if status == 2 { throw MXFError.writeFailed(String(localized: "Sound writing cancelled.")) }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        let mirror = String(cString: mcaXML)
        return mirror.isEmpty ? nil : mirror
    }

    /// The RDD 52 §8.6.4 mirror of an existing sound MXF's MCA labels, read
    /// back out of the file. Nil when it carries none.
    ///
    /// The rewrap and silence writers return this mirror as a side effect of
    /// writing; a VF and a `copy` OV write no sound at all, and used to ship a
    /// CPL claiming no labelling for a track file that is fully labelled.
    public static func readMCASubDescriptors(_ url: URL) throws -> String? {
        var err = [CChar](repeating: 0, count: 512)
        // Room for a 16-channel layout: ~600 bytes per sub-descriptor.
        var mcaXML = [CChar](repeating: 0, count: 32768)
        let status = url.path.withCString {
            asdcpb_read_mca_labels($0, &mcaXML, 32768, &err, 512)
        }
        if status == 2 { return nil }        // unlabelled source: nothing to mirror
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        let mirror = String(cString: mcaXML)
        return mirror.isEmpty ? nil : mirror
    }

    /// The §8.6.4 mirror of two sub-descriptors carrying every ST 377-4
    /// property, each valued with its own name. For the test suite: see
    /// `asdcpb_mca_mirror_of_populated_descriptors`.
    public static func mcaMirrorOfPopulatedDescriptors() throws -> String {
        var err = [CChar](repeating: 0, count: 512)
        var mcaXML = [CChar](repeating: 0, count: 32768)
        let status = asdcpb_mca_mirror_of_populated_descriptors(&mcaXML, 32768, &err, 512)
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        return String(cString: mcaXML)
    }

    /// The MXF track-file id (WriterInfo AssetUUID) — for verifying the MXF's
    /// identity matches the CPL/ASSETMAP reference.
    public static func readAssetUUID(_ url: URL) throws -> String {
        var buf = [CChar](repeating: 0, count: 64)
        var err = [CChar](repeating: 0, count: 512)
        let status = url.path.withCString { asdcpb_read_mxf_asset_uuid($0, &buf, 64, &err, 512) }
        guard status == 0 else { throw MXFError.writeFailed(String(cString: err)) }
        return String(cString: buf)
    }
}
