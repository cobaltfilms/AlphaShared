import Foundation
import UniformTypeIdentifiers
import AlphaSubCore

extension UTType {
    /// The native AlphaSub project type (`.alphasub`), a zip archive.
    /// Declared as an exported type in the app's Info.plist.
    public static let alphaSubProject = UTType(exportedAs: "be.cobaltfilms.alphasub.project",
                                               conformingTo: .zip)
}

/// Read/write the native `.alphasub` project format.
///
/// An `.alphasub` file is a plain zip archive containing:
///   • `project.json`  — the `SubtitleDocument` (subtitles, frame rate, metadata,
///                        and the media *reference* — the media is not embedded).
///   • `waveform.bin`  — the cached waveform peaks, so the timeline draws instantly
///                        on reopen without rescanning the audio (optional).
///   • `spectrogram.bin` — the cached spectral analysis (quantized heatmap +
///                        per-frame voiceness), so the spectrogram overlay and
///                        fused speech regions restore without re-analysis (optional).
///
/// Zipping is done with `/usr/bin/ditto`, matching how the updater packs/unpacks
/// archives elsewhere in the app.
///
/// This lives in its own library target rather than inside AlphaSUB's
/// executable because AlphaDCP writes `.alphasub` files too: handing a
/// subtitle track to AlphaSUB for correction means producing a project AlphaSUB
/// can open, and a second implementation of the same container is a format that
/// drifts. AlphaDCP already read these archives by re-implementing the unzip
/// inline; that copy goes away with this move.
public enum ProjectArchive {

    public static let projectEntry = "project.json"
    public static let waveformEntry = "waveform.bin"
    public static let spectrogramEntry = "spectrogram.bin"

    public struct Waveform {
        public var samples: [Float]
        public var duration: Double

        public init(samples: [Float], duration: Double) {
            self.samples = samples
            self.duration = duration
        }
    }

    public enum ArchiveError: LocalizedError {
        case message(String)
        public var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    // MARK: Write

    public static func write(document: SubtitleDocument,
                      waveform: Waveform?,
                      spectrogram: SpectrogramData? = nil,
                      to url: URL) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("alphasub-save-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        // Ensure the written document version reflects only the features actually
        // used. This keeps projects openable in older releases whenever possible.
        var document = document
        document.version = document.requiredVersion

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let projectData = try encoder.encode(document)
        try projectData.write(to: staging.appendingPathComponent(projectEntry))

        if let waveform, !waveform.samples.isEmpty {
            let data = encodeWaveform(samples: waveform.samples, duration: waveform.duration)
            try data.write(to: staging.appendingPathComponent(waveformEntry))
        }

        if let spectrogram, spectrogram.frames > 0, !spectrogram.magnitudes.isEmpty {
            let data = encodeSpectrogram(spectrogram)
            try data.write(to: staging.appendingPathComponent(spectrogramEntry))
        }

        // Zip the *contents* of the staging dir (no parent folder) into a temp
        // file, then move it over the destination so saving is atomic-ish and
        // works whether or not the target already exists.
        let tempZip = fm.temporaryDirectory
            .appendingPathComponent("alphasub-save-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tempZip) }

        try runDitto(["-c", "-k", "--sequesterRsrc", staging.path, tempZip.path],
                     failure: "Could not write the project archive.")

        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try fm.moveItem(at: tempZip, to: url)
    }

    // MARK: Read

    /// The most each entry may inflate to.
    ///
    /// The archive used to be unpacked whole with `ditto -x`, which inflates
    /// every entry to whatever its stream produces — the sizes a zip states
    /// are not checked, so a few kilobytes could fill the disk (security
    /// review 2026-12-02, L-1). Now only the three known entries are read, in
    /// memory, and inflation stops at these caps.
    ///
    /// A project file is a few megabytes even for a feature with several
    /// tracks and its DCP and AI metadata, so 64 MB is ample, and past it the
    /// project does not open. The two caches are worth 256 MB each — the
    /// spectrogram grows 12.8 KB a second, about five and a half hours of
    /// audio — and one past its cap is dropped rather than fatal: the app
    /// recomputes it from the media, as for a project saved without one.
    public static let maxProjectBytes = 64 << 20
    public static let maxCacheBytes = 256 << 20

    public static func read(from url: URL) throws
        -> (document: SubtitleDocument, waveform: Waveform?, spectrogram: SpectrogramData?) {
        let limits = [projectEntry: maxProjectBytes, waveformEntry: maxCacheBytes, spectrogramEntry: maxCacheBytes]
        let (entries, tooLarge) = try ProjectZip.read(limits, from: url,
                                                      maxTotalBytes: limits.values.reduce(0, +))
        if tooLarge.contains(projectEntry) { throw ProjectZip.ZipError.tooLarge(projectEntry) }

        guard let projectData = entries[projectEntry] else {
            throw ArchiveError.message(String(localized: "This doesn't look like an AlphaSUB project (no \(projectEntry))."))
        }
        let document = try JSONDecoder().decode(SubtitleDocument.self, from: projectData)

        let waveform = entries[waveformEntry].flatMap(decodeWaveform)
        let spectrogram = entries[spectrogramEntry].flatMap(decodeSpectrogram)
        return (document, waveform, spectrogram)
    }

    // MARK: ditto

    private static func runDitto(_ args: [String], failure: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = args
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw ArchiveError.message(failure) }
    }

    // MARK: Waveform binary codec
    //
    // Layout (little-endian; both supported macOS archs are little-endian):
    //   "ASWF" magic (4 bytes) | version UInt32 | duration Float64 | count UInt32 | count × Float32

    private static let waveformMagic: [UInt8] = [0x41, 0x53, 0x57, 0x46] // "ASWF"
    private static let waveformVersion: UInt32 = 1

    private static func encodeWaveform(samples: [Float], duration: Double) -> Data {
        var data = Data()
        data.append(contentsOf: waveformMagic)
        withUnsafeBytes(of: waveformVersion.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: duration.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(samples.count).littleEndian) { data.append(contentsOf: $0) }
        samples.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(start: buf.baseAddress, count: buf.count))
        }
        return data
    }

    private static func decodeWaveform(_ data: Data) -> Waveform? {
        let headerSize = 4 + 4 + 8 + 4
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> Waveform? in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            guard Array(UnsafeBufferPointer(start: base, count: 4)) == waveformMagic else { return nil }
            var offset = 4
            func readU32() -> UInt32 {
                let v = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                offset += 4; return v
            }
            func readU64() -> UInt64 {
                let v = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
                offset += 8; return v
            }
            _ = readU32() // version (only v1 today)
            let duration = Double(bitPattern: readU64())
            let count = Int(readU32())
            guard count <= (data.count - offset) / MemoryLayout<Float>.size else { return nil }
            var samples = [Float](repeating: 0, count: count)
            for i in 0..<count {
                samples[i] = raw.loadUnaligned(fromByteOffset: offset + i * 4, as: Float.self)
            }
            return Waveform(samples: samples, duration: duration)
        }
    }

    // MARK: Spectrogram binary codec
    //
    // Layout (little-endian):
    //   "ASSG" magic (4) | version UInt32 | frames UInt32 | bins UInt32
    //   | sampleRate Float64 | hopSeconds Float64
    //   | minFrequency Float64 | maxFrequency Float64
    //   | magCount UInt32 | magCount × UInt8
    //   | voiceCount UInt32 | voiceCount × Float32

    private static let spectrogramMagic: [UInt8] = [0x41, 0x53, 0x53, 0x47] // "ASSG"
    private static let spectrogramVersion: UInt32 = 1

    private static func encodeSpectrogram(_ s: SpectrogramData) -> Data {
        var data = Data()
        data.append(contentsOf: spectrogramMagic)
        withUnsafeBytes(of: spectrogramVersion.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(s.frames).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(s.bins).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: s.sampleRate.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: s.hopSeconds.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: s.minFrequency.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: s.maxFrequency.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(s.magnitudes.count).littleEndian) { data.append(contentsOf: $0) }
        s.magnitudes.withUnsafeBufferPointer { data.append($0.baseAddress!, count: $0.count) }
        withUnsafeBytes(of: UInt32(s.voiceness.count).littleEndian) { data.append(contentsOf: $0) }
        s.voiceness.withUnsafeBufferPointer { buf in
            data.append(UnsafeBufferPointer(start: buf.baseAddress, count: buf.count))
        }
        return data
    }

    private static func decodeSpectrogram(_ data: Data) -> SpectrogramData? {
        let headerSize = 4 + 4 + 4 + 4 + 8 + 8 + 8 + 8 + 4
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> SpectrogramData? in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            guard Array(UnsafeBufferPointer(start: base, count: 4)) == spectrogramMagic else { return nil }
            var offset = 4
            func readU32() -> UInt32 {
                let v = raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                offset += 4; return v
            }
            func readF64() -> Double {
                let v = raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian
                offset += 8; return Double(bitPattern: v)
            }
            _ = readU32() // version (only v1 today)
            let frames = Int(readU32())
            let bins = Int(readU32())
            let sampleRate = readF64()
            let hopSeconds = readF64()
            let minFrequency = readF64()
            let maxFrequency = readF64()

            let magCount = Int(readU32())
            // Both grid counts are the file's, and their product overflowed
            // in the image code for values near 2^32 (L-1): no such grid.
            let (_, overflow) = frames.multipliedReportingOverflow(by: bins)
            guard !overflow, magCount <= data.count - offset else { return nil }
            var magnitudes = [UInt8](repeating: 0, count: magCount)
            magnitudes.withUnsafeMutableBytes { dst in
                dst.copyMemory(from: UnsafeRawBufferPointer(start: base + offset, count: magCount))
            }
            offset += magCount

            guard data.count >= offset + 4 else { return nil }
            let voiceCount = Int(readU32())
            guard voiceCount <= (data.count - offset) / 4 else { return nil }
            var voiceness = [Float](repeating: 0, count: voiceCount)
            for i in 0..<voiceCount {
                voiceness[i] = raw.loadUnaligned(fromByteOffset: offset + i * 4, as: Float.self)
            }

            return SpectrogramData(
                frames: frames, bins: bins, sampleRate: sampleRate, hopSeconds: hopSeconds,
                minFrequency: minFrequency, maxFrequency: maxFrequency,
                magnitudes: magnitudes, voiceness: voiceness)
        }
    }
}
