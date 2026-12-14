import Foundation
import AudioToolbox
import CoreAudio
import CoreMedia
import os
import AlphaSubCore

// MARK: - Every channel, on the interface you chose
//
// AVPlayer plays to one device and decides itself how a file's channels meet
// that device's: a 5.1 file on a 16-channel interface comes out however
// AVFoundation thinks best, and there is no way to say "LFE on 3, centre on
// 4". So, while it plays at normal speed, the player is kept as the clock and
// nothing else: its sound is taken off at the tap, stamped with the media time
// it belongs to, and played here by an output unit opened on the chosen
// interface with as many channels as the routing has outputs.
//
// The routing matrix is applied HERE, at the moment of playing, not when the
// tap runs: the tap runs ahead of what is heard by however much AVPlayer
// buffers, and a routing change applied there would be heard that much later.
//
// Synchronisation is by media time, not by arrival. Each render asks the
// player's timebase what media time will be audible when this buffer reaches
// the speakers (the interface's latency included) and reads the samples for
// exactly that time. AVPlayer's own picture/sound alignment is therefore kept,
// whatever its buffering; a seek, a stall or a drift shows up as a jump in the
// wanted position and is followed at once.
//
// At any other speed — shuttle, reverse, a still frame — this outputs silence
// and the tap leaves AVPlayer's own sound alone, so JKL is still heard.
//
// The OUTPUT meters are taken here, on the rendered buffer, after the routing
// and the trim: the tap's meters show the programme before routing, these
// show what the interface was given. A solo is a routing too
// (`AudioRoutingMatrix.soloing`), handed over with `setMatrix` like any other.

public final class MultichannelMonitorOutput: @unchecked Sendable {

    public enum Failure: LocalizedError {
        case noSuchDevice
        case audioUnit(String, OSStatus)

        public var errorDescription: String? {
            switch self {
            case .noSuchDevice:
                return String(localized: "The audio interface chosen for monitoring is not connected.")
            case .audioUnit(let step, let status):
                return String(localized: "The audio interface could not be opened (\(step), \(Int(status))).")
            }
        }
    }

    /// Output channels the unit was opened with.
    public let outputChannels: Int
    public let deviceID: AudioDeviceID
    /// The UID it was asked for; nil for the system default.
    public let deviceUID: String?

    private var unit: AudioUnit?
    private let lock = OSAllocatedUnfairLock()

    // Shared with the render thread, under `lock`.
    private var matrix: AudioRoutingMatrix
    private var masterGain: Float = 1
    private var muted = false
    private var delayFrames: Int64 = 0
    private var timebase: CMTimebase?
    private var ring: SourceRing?
    private let sampleRate: Double
    /// Where the last render left off, to read on without a seam while the
    /// wanted position agrees with it.
    private var nextRead: Int64 = .min
    private var presentationLatency: Double = 0
    private var mixScratch: [Float]
    private var readScratch: [Float]
    /// The largest absolute sample on each output since the meters last
    /// took them, after the routing and the monitor trim: what left for the
    /// interface. `outputChannels` wide, allocated once, under `lock`. A raw
    /// buffer rather than an array: an array the main thread had copied would
    /// be copied again on its next write here — an allocation on the render
    /// thread.
    private let outputPeaks: UnsafeMutablePointer<Float>
    /// Whether anything was rendered into `outputPeaks` since they were taken.
    private var outputPeaksWritten = false

    private static let maximumFrames = 8_192

    /// Opens `deviceUID` (nil: the system's default output) for `outputs`
    /// channels — fewer if the interface has fewer.
    public convenience init(deviceUID: String?, outputs: Int, matrix: AudioRoutingMatrix,
                            sampleRate: Double = 48_000) throws {
        guard let device = deviceUID.flatMap(AudioOutputDevices.deviceID(forUID:))
                ?? AudioOutputDevices.defaultOutputDevice() else {
            throw Failure.noSuchDevice
        }
        let available = max(1, AudioOutputDevices.outputChannelCount(of: device))
        self.init(device: device, deviceUID: deviceUID, outputChannels: min(outputs, available),
                  matrix: matrix, sampleRate: sampleRate,
                  latency: AudioOutputDevices.presentationLatency(of: device))
        // Every stored property is set by now, so a throw here still runs
        // `deinit`, which disposes of a half-opened unit and the peaks.
        try open()
    }

    /// An output with no interface behind it: nothing is opened and nothing
    /// plays, but the settings, `accept` and the meters behave as on a real
    /// one. For tests — of this package, and of an app that wants to see the
    /// routing it hands over (`currentMatrix`).
    public static func offline(outputs: Int, matrix: AudioRoutingMatrix,
                               sampleRate: Double = 48_000) -> MultichannelMonitorOutput {
        MultichannelMonitorOutput(device: AudioObjectID(kAudioObjectUnknown), deviceUID: nil,
                                  outputChannels: outputs, matrix: matrix,
                                  sampleRate: sampleRate, latency: 0)
    }

    private init(device: AudioDeviceID, deviceUID: String?, outputChannels channels: Int,
                 matrix: AudioRoutingMatrix, sampleRate: Double, latency: Double) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000
        deviceID = device
        self.deviceUID = deviceUID
        outputChannels = max(1, channels)
        var fitted = matrix
        fitted.resize(outputs: outputChannels, sources: matrix.sources)
        self.matrix = fitted
        mixScratch = [Float](repeating: 0, count: Self.maximumFrames * outputChannels)
        readScratch = [Float](repeating: 0, count: Self.maximumFrames * AudioRoutingMatrix.maximumChannels)
        outputPeaks = UnsafeMutablePointer<Float>.allocate(capacity: outputChannels)
        outputPeaks.initialize(repeating: 0, count: outputChannels)
        presentationLatency = latency
    }

    deinit {
        // The unit first: once it is disposed no render can still be
        // writing into the peaks.
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        outputPeaks.deallocate()
    }

    // MARK: Settings, from any thread

    public func setMatrix(_ new: AudioRoutingMatrix) {
        var fitted = new
        fitted.resize(outputs: outputChannels, sources: new.sources)
        lock.lock(); matrix = fitted; lock.unlock()
    }

    /// The routing being played, as fitted to this output's width: what
    /// `setMatrix` was last handed, solo included.
    public var currentMatrix: AudioRoutingMatrix {
        lock.withLock { matrix }
    }

    public func setMasterGainDB(_ dB: Double) {
        let linear = Float(pow(10, dB / 20))
        lock.withLock { masterGain = linear }
    }

    /// Holds the sound back, to meet a picture that arrives late (an SDI
    /// chain, a projector). Positive only.
    public func setDelayMilliseconds(_ ms: Int) {
        lock.withLock { delayFrames = Int64(Double(max(0, ms)) / 1000 * sampleRate) }
    }

    /// Silences the interface without giving the sound back to AVPlayer —
    /// for while the sound leaves by another output (SDI).
    public var isMuted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return muted }
        set { lock.lock(); muted = newValue; lock.unlock() }
    }

    /// The player item's clock. Replaced on every load.
    public func setTimebase(_ timebase: CMTimebase?) {
        lock.withLock {
            self.timebase = timebase
            nextRead = .min
        }
    }

    // MARK: Output meters, from the main thread

    /// The largest absolute sample on each of the interface's outputs since
    /// the last call — after the routing, any solo in it, and the monitor
    /// trim: what was handed to the interface — and starts again from
    /// silence. `peaks` is made `outputChannels` wide. Returns false when
    /// nothing was played since (paused, shuttle, muted, or a rate the output
    /// was not opened at), so a meter can fall rather than read a level.
    ///
    /// For a display timer: it takes the render thread's lock for a copy of
    /// a few floats, as the settings above do.
    @discardableResult
    public func takeOutputPeaks(into peaks: inout [Float]) -> Bool {
        if peaks.count != outputChannels {
            peaks = [Float](repeating: 0, count: outputChannels)
        }
        let width = outputChannels
        // The buffer is made unique before the lock is taken, so no copy of
        // it is ever made while the render thread waits.
        return peaks.withUnsafeMutableBufferPointer { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            lock.lock()
            defer { lock.unlock() }
            base.update(from: outputPeaks, count: width)
            outputPeaks.update(repeating: 0, count: width)
            let written = outputPeaksWritten
            outputPeaksWritten = false
            return written
        }
    }

    /// Raises `peaks[c]` to the largest absolute sample of channel `c` in
    /// `frames` interleaved frames `channels` wide. Real-time safe.
    static func accumulatePeaks(of samples: UnsafePointer<Float>, channels: Int, frames: Int,
                                into peaks: UnsafeMutablePointer<Float>) {
        guard channels > 0, frames > 0 else { return }
        var s = samples
        for _ in 0..<frames {
            for channel in 0..<channels {
                let a = abs(s[channel])
                if a > peaks[channel] { peaks[channel] = a }
            }
            s += channels
        }
    }

    // MARK: From the tap

    /// Whether the routed path is the one being heard: playing forward at
    /// normal speed. The tap asks before silencing AVPlayer's own sound.
    public var isRouting: Bool {
        lock.withLock {
            guard let timebase else { return false }
            return CMTimebaseGetRate(timebase) == 1
        }
    }

    /// Source samples, interleaved `channels` wide, that start at media
    /// sample `start`. Returns true when they will be heard from here — the
    /// caller then silences the player's own copy.
    @discardableResult
    public func accept(_ samples: UnsafePointer<Float>, channels: Int, frames: Int,
                       startSample start: Int64, sampleRate rate: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        do {
            guard let timebase, CMTimebaseGetRate(timebase) == 1, channels > 0, frames > 0 else {
                return false
            }
            // The unit was opened at one rate; a source at another is left to
            // AVPlayer rather than played at the wrong speed. The owner opens
            // a new output for the new item's rate.
            guard rate == sampleRate else { return false }
            if ring?.channels != channels {
                // Rare (a new item): allocating here is accepted once rather
                // than a ring sized for sixteen channels on every Mac.
                ring = SourceRing(channels: channels, capacityFrames: Int(rate * 6))
                nextRead = .min
            }
            ring?.write(samples, frames: frames, at: start)
            return true
        }
    }

    // MARK: Rendering

    private func open() throws {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw Failure.audioUnit("find", -1)
        }
        var created: AudioUnit?
        try check(AudioComponentInstanceNew(component, &created), "new")
        guard let unit = created else { throw Failure.audioUnit("new", -1) }
        self.unit = unit

        var device = deviceID
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0, &device,
                                       UInt32(MemoryLayout<AudioDeviceID>.size)), "device")
        var format = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * outputChannels), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(4 * outputChannels), mChannelsPerFrame: UInt32(outputChannels),
            mBitsPerChannel: 32, mReserved: 0)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                                       kAudioUnitScope_Input, 0, &format,
                                       UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "format")
        var maxFrames = UInt32(Self.maximumFrames)
        AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice,
                             kAudioUnitScope_Global, 0, &maxFrames, UInt32(MemoryLayout<UInt32>.size))
        var callback = AURenderCallbackStruct(
            inputProc: { refCon, _, timeStamp, _, frames, ioData in
                let output = Unmanaged<MultichannelMonitorOutput>.fromOpaque(refCon).takeUnretainedValue()
                output.render(timeStamp: timeStamp.pointee, frames: Int(frames), into: ioData)
                return noErr
            },
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback,
                                       kAudioUnitScope_Input, 0, &callback,
                                       UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "callback")
        try check(AudioUnitInitialize(unit), "initialize")
        try check(AudioOutputUnitStart(unit), "start")
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        if status != noErr { throw Failure.audioUnit(step, status) }
    }

    /// The rate the unit was opened at, which the source must match.
    public var openedSampleRate: Double { sampleRate }

    /// The output unit's callback. Internal rather than private so a test can
    /// drive it on an `offline` output.
    func render(timeStamp: AudioTimeStamp, frames: Int,
                        into ioData: UnsafeMutablePointer<AudioBufferList>?) {
        guard let ioData else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(ioData)
        guard let out = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        let width = outputChannels
        let count = min(frames, Self.maximumFrames)
        out.update(repeating: 0, count: frames * width)

        lock.lock()
        defer { lock.unlock() }
        guard !muted, let timebase, let ring, CMTimebaseGetRate(timebase) == 1,
              timeStamp.mFlags.contains(.hostTimeValid) else {
            nextRead = .min
            return
        }
        // The media time that will be audible when this buffer is.
        let host = CMClockMakeHostTimeFromSystemUnits(timeStamp.mHostTime)
        let heard = CMTimeAdd(host, CMTime(seconds: presentationLatency, preferredTimescale: 1_000_000_000))
        let media = CMSyncConvertTime(heard, from: CMClockGetHostTimeClock(), to: timebase)
        guard media.isNumeric else { return }
        let wanted = Int64((media.seconds * sampleRate).rounded()) - delayFrames
        // Read on from where the last buffer stopped unless that has drifted
        // more than 10 ms from where the clock says: a seam every buffer from
        // rounding is worse than one correction after a seek.
        let tolerance = Int64(sampleRate / 100)
        let start = (nextRead != .min && abs(wanted - nextRead) <= tolerance) ? nextRead : wanted
        nextRead = start + Int64(count)

        let channels = ring.channels
        readScratch.withUnsafeMutableBufferPointer { read in
            guard let readBase = read.baseAddress else { return }
            ring.read(into: readBase, frames: count, at: start)
            matrix.apply(source: readBase, sourceChannels: channels, frameCount: count,
                         into: out, masterGain: masterGain)
        }
        // Metered after everything that changes what is heard, and on the
        // buffer itself: the output meters read what the interface was given.
        Self.accumulatePeaks(of: out, channels: width, frames: count, into: outputPeaks)
        outputPeaksWritten = true
    }
}

// MARK: - Source samples by media position

/// Interleaved source frames, kept by the media sample they belong to, for
/// the last few seconds. Not thread-safe on its own: the owner's lock guards it.
final class SourceRing {
    let channels: Int
    let capacity: Int
    private var storage: [Float]
    /// Media samples [validStart, validEnd) are held.
    private(set) var validStart: Int64 = 0
    private(set) var validEnd: Int64 = 0

    init(channels: Int, capacityFrames: Int) {
        self.channels = max(1, channels)
        self.capacity = max(1, capacityFrames)
        storage = [Float](repeating: 0, count: self.capacity * self.channels)
    }

    /// Frames that do not follow on from what is held (a seek, a loop) start
    /// the ring again from `start`.
    func write(_ samples: UnsafePointer<Float>, frames: Int, at start: Int64) {
        guard frames > 0 else { return }
        if start != validEnd || validEnd - validStart == 0 {
            validStart = start
            validEnd = start
        }
        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for frame in 0..<frames {
                let slot = Int((start + Int64(frame)) % Int64(capacity))
                (base + slot * channels).update(from: samples + frame * channels, count: channels)
            }
        }
        validEnd = start + Int64(frames)
        if validEnd - validStart > Int64(capacity) { validStart = validEnd - Int64(capacity) }
    }

    /// Fills `frames` frames from media sample `start`; what is not held is
    /// silence.
    func read(into destination: UnsafeMutablePointer<Float>, frames: Int, at start: Int64) {
        storage.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for frame in 0..<frames {
                let position = start + Int64(frame)
                let target = destination + frame * channels
                if position >= validStart, position < validEnd, position >= 0 {
                    let slot = Int(position % Int64(capacity))
                    target.update(from: base + slot * channels, count: channels)
                } else {
                    target.update(repeating: 0, count: channels)
                }
            }
        }
    }
}
