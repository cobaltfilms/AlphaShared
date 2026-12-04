import Foundation
import AlphaSubCore
import AlphaSubColor

/// Persists subtitle appearance / display settings and player options.
/// Keys must never change — they hold users' existing data.
public struct SubtitleSettingsStore {
    public static let appearanceKey      = "alphasub.appearance"
    public static let displaySettingsKey = "alphasub.displaySettings"
    public static let colorManagedKey    = "alphasub.colorManagedVideo"
    public static let videoRangeKey      = "alphasub.videoRange"
    public static let downmixKey         = "alphasub.downmixToStereo"
    public static let activePictureKeyPrefix = "alphasub.activePicture."
    public static let deckLinkDeviceKey    = "alphasub.deckLinkDeviceID"
    public static let deckLinkCleanFeedKey = "alphasub.deckLinkCleanFeed"
    public static let deckLinkFillsFrameKey = "alphasub.deckLinkFillsFrame"
    public static let deckLinkEmbedAudioKey = "alphasub.deckLinkEmbedAudio"
    public static let deckLinkModeIDKey    = "alphasub.deckLinkModeID"
    public static let deckLinkPixelFormatKey = "alphasub.deckLinkPixelFormat"
    public static let deckLinkColorSpaceKey = "alphasub.deckLinkColorSpace"
    // SDI Output: what the card converts its output to on the wire, and how
    // the wire is arranged. Device settings, but the choice is the user's, so
    // it is remembered here like every other output preference.
    public static let deckLinkSDIColorSpaceKey = "alphasub.deckLinkSDIColorSpace"
    public static let deckLinkSDILinkKey = "alphasub.deckLinkSDILink"
    public static let deckLinkSDI3GKey = "alphasub.deckLinkSDI3G"
    public static let deckLinkAudioOffsetMsKey = "alphasub.deckLinkAudioOffsetMs"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Apple color management for video. Default ON (accurate).
    public var colorManagedVideo: Bool {
        get { defaults.object(forKey: Self.colorManagedKey) == nil
              ? true
              : defaults.bool(forKey: Self.colorManagedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.colorManagedKey) }
    }

    /// Code-value window the DCP picture is decoded into. Default full range.
    ///
    /// Stored as the enum's raw string rather than a Bool so a third range
    /// (there are more in the wild than these two) does not need a migration.
    public var videoRange: ColorRange {
        get { defaults.string(forKey: Self.videoRangeKey)
                .flatMap(ColorRange.init(rawValue:)) ?? .full }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.videoRangeKey) }
    }

    /// ITU-R BS.775 stereo downmix monitoring for >2-channel sources. Default ON.
    public var downmixToStereo: Bool {
        get { defaults.object(forKey: Self.downmixKey) == nil
              ? true
              : defaults.bool(forKey: Self.downmixKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.downmixKey) }
    }

    /// Persistent id of the user's chosen DeckLink output device (nil = none).
    public var deckLinkDeviceID: String? {
        get { defaults.string(forKey: Self.deckLinkDeviceKey) }
        nonmutating set {
            if let id = newValue { defaults.set(id, forKey: Self.deckLinkDeviceKey) }
            else { defaults.removeObject(forKey: Self.deckLinkDeviceKey) }
        }
    }

    /// Output a clean feed (no burned-in subtitles). Default OFF.
    public var deckLinkCleanFeed: Bool {
        get { defaults.bool(forKey: Self.deckLinkCleanFeedKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkCleanFeedKey) }
    }

    /// Fill the output raster and crop the overhang instead of fitting the
    /// whole picture between black bars (`DeckLinkFillFrameToggle`). Default OFF.
    public var deckLinkFillsFrame: Bool {
        get { defaults.bool(forKey: Self.deckLinkFillsFrameKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkFillsFrameKey) }
    }

    /// Embed downmixed stereo audio in the DeckLink output. Default ON.
    public var deckLinkEmbedAudio: Bool {
        get { defaults.object(forKey: Self.deckLinkEmbedAudioKey) == nil
              ? true
              : defaults.bool(forKey: Self.deckLinkEmbedAudioKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkEmbedAudioKey) }
    }

    /// Chosen output display mode (raw BMDDisplayMode id). nil = auto/none.
    public var deckLinkModeID: Int64? {
        get { defaults.object(forKey: Self.deckLinkModeIDKey) == nil
              ? nil
              : defaults.object(forKey: Self.deckLinkModeIDKey) as? Int64 }
        nonmutating set {
            if let v = newValue { defaults.set(NSNumber(value: v), forKey: Self.deckLinkModeIDKey) }
            else { defaults.removeObject(forKey: Self.deckLinkModeIDKey) }
        }
    }

    /// Chosen output pixel format raw value (DeckLinkPixelFormat). Default 0 = 8-bit YUV 4:2:2.
    public var deckLinkPixelFormat: Int {
        get { defaults.integer(forKey: Self.deckLinkPixelFormatKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkPixelFormatKey) }
    }

    /// Chosen target colour space raw value (DeckLinkColorSpace). Default 0 = Rec.709/BT.1886.
    public var deckLinkSDIColorSpace: Int {
        get { defaults.integer(forKey: Self.deckLinkSDIColorSpaceKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkSDIColorSpaceKey) }
    }

    public var deckLinkSDILink: Int {
        get { defaults.integer(forKey: Self.deckLinkSDILinkKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkSDILinkKey) }
    }

    public var deckLinkSDI3G: Int {
        get { defaults.integer(forKey: Self.deckLinkSDI3GKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkSDI3GKey) }
    }

    public var deckLinkColorSpace: Int {
        get { defaults.integer(forKey: Self.deckLinkColorSpaceKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkColorSpaceKey) }
    }

    /// Manual embedded-audio offset in milliseconds. Positive delays audio
    /// (lip-sync compensation); negative advances it. Default 0.
    public var deckLinkAudioOffsetMs: Int {
        get { defaults.object(forKey: Self.deckLinkAudioOffsetMsKey) == nil
              ? 0
              : defaults.integer(forKey: Self.deckLinkAudioOffsetMsKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.deckLinkAudioOffsetMsKey) }
    }

    public func loadAppearance() -> SubtitleAppearance {
        guard let data = defaults.data(forKey: Self.appearanceKey),
              let value = try? JSONDecoder().decode(SubtitleAppearance.self, from: data)
        else { return SubtitleAppearance() }
        return value
    }

    public func loadDisplaySettings() -> SubtitleDisplaySettings {
        guard let data = defaults.data(forKey: Self.displaySettingsKey),
              let value = try? JSONDecoder().decode(SubtitleDisplaySettings.self, from: data)
        else { return SubtitleDisplaySettings() }
        return value
    }

    public func loadActivePictureInsets(forVideoPath path: String) -> PlayerMath.ActivePictureInsets {
        guard let data = defaults.data(forKey: Self.activePictureKeyPrefix + path),
              let v = try? JSONDecoder().decode(PlayerMath.ActivePictureInsets.self, from: data)
        else { return PlayerMath.ActivePictureInsets() }
        return v
    }

    public func persistActivePictureInsets(_ insets: PlayerMath.ActivePictureInsets, forVideoPath path: String) {
        let key = Self.activePictureKeyPrefix + path
        if insets.isZero {
            defaults.removeObject(forKey: key)      // don't accumulate empty entries
        } else if let data = try? JSONEncoder().encode(insets) {
            defaults.set(data, forKey: key)
        }
    }

    public func persist(appearance: SubtitleAppearance, displaySettings: SubtitleDisplaySettings) {
        if let data = try? JSONEncoder().encode(appearance) {
            defaults.set(data, forKey: Self.appearanceKey)
        }
        if let data = try? JSONEncoder().encode(displaySettings) {
            defaults.set(data, forKey: Self.displaySettingsKey)
        }
    }
}
