import Foundation
import AlphaSubCore

// MARK: - Sidecar subtitle files
//
// Platforms that accept caption uploads want a separate SRT/VTT next to the
// video (YouTube, Vimeo, LinkedIn, X; Facebook wants `name.<locale>.srt`).
// Reuses the regular subtitle exporters via FormatRegistry.

public enum SidecarEmitter {

    /// Writes one sidecar per track next to `videoURL`; returns the files written.
    @discardableResult
    public static func emit(tracks: [Track], format: FormatID,
                            besides videoURL: URL, platform: PresetPlatform) throws -> [URL] {
        guard !tracks.isEmpty,
              let exporter = FormatRegistry.shared.exporter(for: format) else { return [] }

        let base = videoURL.deletingPathExtension()
        var written: [URL] = []
        for track in tracks {
            let data = try exporter.export([track], options: nil)
            let url = base.appendingPathExtension(suffix(for: track, platform: platform))
                          .appendingPathExtension(exporter.fileExtension)
            try data.write(to: url)
            written.append(url)
        }
        return written
    }

    /// Language part of the filename. Facebook requires a full locale
    /// (`video.en_US.srt`); everyone else takes a plain language tag.
    static func suffix(for track: Track, platform: PresetPlatform) -> String {
        let raw = track.language.rawValue
        let lang = raw.isEmpty ? "und" : raw
        guard platform == .facebook else { return lang }
        // Facebook locale form: language + region. Best effort from the tag.
        if lang.contains("_") { return lang }
        if lang.contains("-") { return lang.replacingOccurrences(of: "-", with: "_") }
        let region = Locale(identifier: lang).language.region?.identifier
            ?? lang.uppercased()
        return "\(lang)_\(region)"
    }
}
