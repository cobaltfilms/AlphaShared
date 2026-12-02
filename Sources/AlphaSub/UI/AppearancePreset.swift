import Foundation
import SwiftUI

// MARK: - AppearancePreset

/// A named look for the subtitle overlay: everything in `SubtitleAppearance`
/// (font, size, colours, outline) plus the placement fields that live in
/// `SubtitleDisplaySettings` (vertical/horizontal position, line spacing).
///
/// Placement belongs in the preset because a look is only right at a given
/// position — the vertical-video preset is 33 pt bold *at 18 % from the
/// bottom*; applying the type without the position gives neither.
public struct AppearancePreset: Identifiable, Codable, Equatable {
    public var id: String
    public var name: String
    public var appearance: SubtitleAppearance
    public var vPosition: Double
    public var hPosition: Double
    public var lineSpacing: Double

    public init(
        id: String = "user_\(UUID().uuidString)",
        name: String,
        appearance: SubtitleAppearance,
        vPosition: Double,
        hPosition: Double = 0,
        lineSpacing: Double = 6.0
    ) {
        self.id = id
        self.name = name
        self.appearance = appearance
        self.vPosition = vPosition
        self.hPosition = hPosition
        self.lineSpacing = lineSpacing
    }

    public var isUserDefined: Bool { id.hasPrefix("user_") }

    /// Apply this preset to the live appearance + display settings.
    public func apply(to appearance: inout SubtitleAppearance,
                      display: inout SubtitleDisplaySettings) {
        appearance = self.appearance
        display.vPosition = vPosition
        display.hPosition = hPosition
        display.lineSpacing = lineSpacing
    }

    /// Whether the current settings still match this preset (drives the
    /// checkmark in the menu). Colours are compared loosely — round-tripping
    /// through the colour panel can shift a component by a hair.
    public func matches(_ appearance: SubtitleAppearance,
                        _ display: SubtitleDisplaySettings) -> Bool {
        self.appearance == appearance
            && abs(display.vPosition - vPosition) < 0.5
            && abs(display.hPosition - hPosition) < 0.5
    }
}

// MARK: - Built-ins

public extension AppearancePreset {
    /// SMPTE 428-7 cinema look — the preset the panel has always had.
    static let cinemaDCP = AppearancePreset(
        id: "builtin_cinema",
        name: String(localized: "Cinema (DCP)"),
        appearance: .cinema,
        vPosition: 8.0,
        hPosition: 0,
        lineSpacing: 7.0
    )

    /// Vertical / social (9:16). Bigger, bold type with a heavier outline so
    /// it survives re-compression on social platforms, lifted to 18 % so it
    /// clears the caption/UI furniture those players overlay at the bottom.
    static let vertical = AppearancePreset(
        id: "builtin_vertical",
        name: String(localized: "Vertical Video (9:16)"),
        appearance: SubtitleAppearance(
            fontName: "Helvetica Neue",
            fontSize: 33,
            isBold: true,
            textColor: .white,
            backgroundColor: .black,
            backgroundOpacity: 0,
            showBackground: false,
            showBorder: true,
            borderWidth: 2,
            borderBlur: false,
            borderOutsideOnly: true,
            borderColor: .black
        ),
        vPosition: 18.0,
        hPosition: 0,
        lineSpacing: 6.0
    )

    static let builtIns: [AppearancePreset] = [.cinemaDCP, .vertical]
}

// MARK: - Store

/// User-saved appearance presets, persisted in `UserDefaults`.
///
/// Mirrors `UserPresetStore` (duration presets) but is a separate list: the
/// two answer different questions — how cues are *timed and measured* versus
/// how they *look*.
public final class AppearancePresetStore: ObservableObject {
    public static let shared = AppearancePresetStore()

    private static let storageKey = "alphasub.appearancePresets"
    private let defaults: UserDefaults

    @Published public private(set) var presets: [AppearancePreset] = []

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        presets = loadAll()
    }

    /// Built-ins first, then the user's own.
    public var allPresets: [AppearancePreset] { AppearancePreset.builtIns + presets }

    private func loadAll() -> [AppearancePreset] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([AppearancePreset].self, from: data)
        else { return [] }
        return decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(presets) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// Save the current look under `name`. A name already in use is
    /// overwritten rather than duplicated.
    @discardableResult
    public func save(name: String,
                     appearance: SubtitleAppearance,
                     display: SubtitleDisplaySettings) -> AppearancePreset {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let finalName = trimmed.isEmpty ? String(localized: "My Preset") : trimmed
        let preset = AppearancePreset(
            name: finalName,
            appearance: appearance,
            vPosition: display.vPosition,
            hPosition: display.hPosition,
            lineSpacing: display.lineSpacing
        )
        if let existing = presets.firstIndex(where: {
            $0.name.compare(finalName, options: .caseInsensitive) == .orderedSame
        }) {
            var replacement = preset
            replacement.id = presets[existing].id
            presets[existing] = replacement
            persist()
            return replacement
        }
        presets.append(preset)
        persist()
        return preset
    }

    /// Overwrite an existing user preset with the current look, keeping its
    /// name and ID (the "edit" path).
    public func update(id: String,
                       appearance: SubtitleAppearance,
                       display: SubtitleDisplaySettings) {
        guard let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].appearance = appearance
        presets[i].vPosition = display.vPosition
        presets[i].hPosition = display.hPosition
        presets[i].lineSpacing = display.lineSpacing
        persist()
    }

    public func rename(id: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let i = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[i].name = trimmed
        persist()
    }

    public func delete(id: String) {
        presets.removeAll { $0.id == id }
        persist()
    }
}
