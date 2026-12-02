import Foundation

// MARK: - Trimming SDI audio against the picture
//
// The A/V offset used to be handed to the card as a stream time, and the card
// threw it away. DeckLink's audio output is opened as a CONTINUOUS stream, and
// the SDK is explicit about what that means: samples "queue to play back
// immediately after currently buffered samples", and streamTime "may be set to
// zero". Order of arrival is the whole schedule. So an offset expressed as a
// timestamp was decorative — the control moved, the sound did not.
//
// In a continuous stream the only way to move audio relative to picture is to
// change how many samples are in front of it: insert silence to delay, discard
// samples to advance. That is what this computes. Sample-domain, so a 40 ms
// trim is 1920 frames at 48 kHz and not a request the driver is free to ignore.
//
// Pure and synchronous: the audio tap runs on a real-time thread and must not
// allocate or block, so the decision is arithmetic and the caller does the
// copying.

public struct DeckLinkAudioTrim: Equatable, Sendable {

    /// What to do with one chunk of tapped audio, in order: emit `silenceFrames`
    /// of silence, discard `dropFrames` from the head of the chunk, then send
    /// the remaining `passFrames`.
    public struct Plan: Equatable, Sendable {
        public var silenceFrames: Int
        public var dropFrames: Int
        public var passFrames: Int

        public init(silenceFrames: Int = 0, dropFrames: Int = 0, passFrames: Int = 0) {
            self.silenceFrames = silenceFrames
            self.dropFrames = dropFrames
            self.passFrames = passFrames
        }
    }

    public let sampleRate: Int
    /// Never insert more than this in one go. The UI offers ±200 ms and the
    /// stepper ±500; a stray value should not ask the card to swallow a minute
    /// of silence, which on a continuous stream can never be taken back.
    public let maximumTrimFrames: Int

    /// Where the audio currently sits relative to where it would sit untrimmed.
    private var appliedFrames = 0
    private var pendingSilence = 0
    private var pendingDrop = 0

    public init(sampleRate: Int = 48_000, maximumTrimSeconds: Double = 1.0) {
        self.sampleRate = sampleRate
        self.maximumTrimFrames = Int(Double(sampleRate) * maximumTrimSeconds)
    }

    /// Frames of trim currently applied — positive means audio has been pushed
    /// later. For diagnostics and tests.
    public var appliedOffsetFrames: Int { appliedFrames }

    /// Forget the applied trim. Called when the output restarts: the card's
    /// buffer is gone, so the silence that used to be in front of the audio is
    /// gone with it, and the next chunk starts the correction again.
    public mutating func reset() {
        appliedFrames = 0
        pendingSilence = 0
        pendingDrop = 0
    }

    /// Reconciles the requested offset with what has already been applied and
    /// says what to do with the next `chunkFrames` of tapped audio.
    ///
    /// Only the DIFFERENCE is ever acted on. A steady offset costs one
    /// correction and then nothing: re-inserting silence on every chunk would
    /// walk the sound further behind the picture with each buffer.
    public mutating func plan(chunkFrames: Int, offsetMilliseconds: Int) -> Plan {
        guard chunkFrames > 0 else { return Plan() }

        let wanted = clamp(frames(fromMilliseconds: offsetMilliseconds))
        let delta = wanted - appliedFrames
        if delta > 0 {
            // Delaying: cancel any discard still owed before adding silence, or
            // the two corrections fight each other for the next few chunks.
            let cancelled = min(pendingDrop, delta)
            pendingDrop -= cancelled
            pendingSilence += delta - cancelled
        } else if delta < 0 {
            let advance = -delta
            let cancelled = min(pendingSilence, advance)
            pendingSilence -= cancelled
            pendingDrop += advance - cancelled
        }
        appliedFrames = wanted

        let silence = pendingSilence
        pendingSilence = 0
        // A discard larger than the chunk is spread over the chunks that
        // follow; silence goes out in one piece because it can.
        let drop = min(pendingDrop, chunkFrames)
        pendingDrop -= drop

        return Plan(silenceFrames: silence,
                    dropFrames: drop,
                    passFrames: chunkFrames - drop)
    }

    func frames(fromMilliseconds ms: Int) -> Int {
        Int((Double(ms) / 1000.0 * Double(sampleRate)).rounded())
    }

    private func clamp(_ frames: Int) -> Int {
        min(max(frames, -maximumTrimFrames), maximumTrimFrames)
    }
}
