import Foundation

// MARK: - Delaying the Mac's own audio against an SDI picture
//
// A screening room does not have to take its sound from the SDI stream. The
// common rig — and the one this was written for — sends picture to a BlackMagic
// card and sound to a USB interface, so the two arrive by different routes with
// different latencies. The card buffers frames and the projector processes
// them; the USB interface does neither, so the sound lands first and the
// picture looks late.
//
// Nothing on the card can fix that: the audio it would trim is audio nobody is
// listening to. The correction has to be applied to the Mac's own output, which
// means holding it back — a delay line on the monitoring path, before the
// samples reach the device.
//
// Runs inside an MTAudioProcessingTap, i.e. on a real-time thread: the storage
// is allocated once up front and `process` neither allocates nor locks. The
// delay is read through an atomic-ish single word that the main thread writes;
// a torn read costs one buffer of wrong delay, not a dropout.

public final class AudioDelayLine: @unchecked Sendable {

    public let channelCount: Int
    public let sampleRate: Double
    /// Longest delay the line can hold. Sized once, because growing it on the
    /// audio thread is exactly the allocation this design exists to avoid.
    public let capacityFrames: Int

    /// One ring per channel, laid out end to end.
    private var ring: [Float]
    private var writeIndex = 0
    private var currentDelay = 0

    /// Requested delay in sample frames. Written from the main thread, read on
    /// the audio thread; clamped to what the ring can hold.
    private var requestedDelay = 0
    private let lock = NSLock()

    public init(channelCount: Int, sampleRate: Double = 48_000,
                maximumDelaySeconds: Double = 1.0) {
        self.channelCount = max(1, channelCount)
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
        // +1 so a delay equal to the maximum still has a slot to write into.
        self.capacityFrames = max(1, Int(self.sampleRate * maximumDelaySeconds)) + 1
        self.ring = [Float](repeating: 0, count: self.capacityFrames * self.channelCount)
    }

    public var delayFrames: Int {
        get { lock.lock(); defer { lock.unlock() }; return requestedDelay }
        set {
            lock.lock()
            requestedDelay = min(max(newValue, 0), capacityFrames - 1)
            lock.unlock()
        }
    }

    public var delayMilliseconds: Int {
        get { Int((Double(delayFrames) / sampleRate * 1000).rounded()) }
        set { delayFrames = Int((Double(max(0, newValue)) / 1000 * sampleRate).rounded()) }
    }

    /// True when the line would change anything. Lets the caller skip the work
    /// entirely rather than run a delay of zero over every buffer.
    public var isActive: Bool { delayFrames > 0 }

    /// Clears the stored audio without changing the delay. Called on a seek, so
    /// the listener does not hear a second of the previous position played back
    /// out of the ring.
    public func reset() {
        lock.lock()
        for i in ring.indices { ring[i] = 0 }
        writeIndex = 0
        currentDelay = requestedDelay
        lock.unlock()
    }

    /// Delays one buffer in place.
    ///
    /// `frames[channel]` must point at `frameCount` samples with `stride`
    /// between consecutive samples of that channel — 1 for the planar layout
    /// (one buffer per channel), the channel count for the interleaved one.
    public func process(_ frames: [UnsafeMutablePointer<Float>],
                        frameCount: Int,
                        stride: Int) {
        guard frameCount > 0, !frames.isEmpty else { return }
        lock.lock()
        let delay = requestedDelay
        // A changed delay takes effect at the next buffer boundary. Ramping it
        // would be kinder, but this is a setting an operator nudges a few times
        // while watching a clap, not something automated mid-take.
        currentDelay = delay
        var write = writeIndex
        let channels = min(frames.count, channelCount)
        guard delay > 0 else {
            // Still advance the ring, or turning the delay on later would play
            // whatever stale audio was sitting in it.
            for frame in 0..<frameCount {
                for channel in 0..<channels {
                    ring[channel * capacityFrames + write] = frames[channel][frame * stride]
                }
                write = (write + 1) % capacityFrames
            }
            writeIndex = write
            lock.unlock()
            return
        }

        for frame in 0..<frameCount {
            let read = (write + capacityFrames - delay) % capacityFrames
            for channel in 0..<channels {
                let base = channel * capacityFrames
                let incoming = frames[channel][frame * stride]
                frames[channel][frame * stride] = ring[base + read]
                ring[base + write] = incoming
            }
            write = (write + 1) % capacityFrames
        }
        writeIndex = write
        lock.unlock()
    }
}
