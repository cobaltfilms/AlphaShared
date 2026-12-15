import AVFoundation

/// A transport for a composition that has no sound of its own.
///
/// A DCP's picture follows the player's clock, and the player's clock is its
/// sound. A composition with picture and no sound — no sound track at all, or
/// a Version File whose sound is in the Original Version — had no clock: Play
/// did nothing, or ran the previous composition's sound under this picture.
///
/// This is that clock, built in memory: one audio track that is an empty edit
/// for all but the last frame, then one frame of real silence, so the item is
/// exactly the composition's length (a track made only of an empty edit has
/// no length at all). The player plays it in silence, seeks, steps and runs
/// backwards on it as on any sound, and reports its end.
///
/// The frame of silence comes from one file, the same whatever the length:
/// `silenceFileByteCount` bytes, written once into the temporary directory
/// and reused by every transport (and by later launches). macOS clears it
/// with the rest of the temporary directory.
public enum SilentTransport {

    public enum Failure: Error { case noSilence }

    /// The silence the last frame is cut from: 0.1 s, 48 kHz, mono, 16-bit.
    static let silenceSampleRate = 48_000
    static let silenceSamples = 4_800
    /// The size of that file, header included.
    public static let silenceFileByteCount = 44 + silenceSamples * 2

    /// An asset exactly `frames` edit units long at `editRateNum/editRateDen`
    /// frames per second, silent throughout. Its duration's timescale is the
    /// edit rate's numerator (24000 for 24000/1001), so it is exact.
    /// `directory`: where the silence file is kept — the temporary directory
    /// unless a test gives one of its own.
    public static func asset(frames: Int, editRateNum: Int, editRateDen: Int = 1,
                             directory: URL? = nil) async throws -> AVAsset {
        guard frames > 0, editRateNum > 0, editRateDen > 0,
              // One frame must fit in the silence: rates down to 0.5 fps.
              editRateDen * silenceSampleRate <= editRateNum * silenceSamples * 2
        else { throw Failure.noSilence }
        let total = duration(frames: frames, editRateNum: editRateNum, editRateDen: editRateDen)
        let frame = duration(frames: 1, editRateNum: editRateNum, editRateDen: editRateDen)
        let silence = AVURLAsset(url: try silenceFile(in: directory))
        guard let source = try await silence.loadTracks(withMediaType: .audio).first,
              CMTimeCompare(try await silence.load(.duration), frame) >= 0
        else { throw Failure.noSilence }

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.noSilence }
        let lastFrame = CMTimeSubtract(total, frame)
        try track.insertTimeRange(CMTimeRange(start: .zero, duration: frame), of: source, at: .zero)
        if CMTimeCompare(lastFrame, .zero) > 0 {
            // Push the frame of silence to the end: everything before it is empty.
            track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: lastFrame))
        }
        return composition
    }

    /// `frames` edit units at `editRateNum/editRateDen`, as an exact time.
    public static func duration(frames: Int, editRateNum: Int, editRateDen: Int = 1) -> CMTime {
        CMTime(value: CMTimeValue(frames) * CMTimeValue(editRateDen), timescale: CMTimeScale(editRateNum))
    }

    private static let fileLock = NSLock()

    /// The one silence file, written if missing or not what it should be.
    static func silenceFile(in directory: URL? = nil) throws -> URL {
        let url = (directory ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("AlphaShared-silence-48k-v1.wav")
        fileLock.lock(); defer { fileLock.unlock() }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size == silenceFileByteCount {
            return url
        }
        try silenceWAV().write(to: url, options: .atomic)
        return url
    }

    static func silenceWAV() -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let dataBytes = UInt32(silenceSamples * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(UInt32(silenceSampleRate)); u32(UInt32(silenceSampleRate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        d.append(Data(count: Int(dataBytes)))
        return d
    }
}
