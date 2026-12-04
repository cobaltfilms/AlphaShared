import Foundation
import SwiftUI
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AlphaSubCore
import AlphaSubUI

/// Subtitles as a transparent PNG per cue, plus a conform list to place them
/// back on the timeline (issue #49).
///
/// Some deliveries can't take a text track at all — the subtitles have to arrive
/// as picture and be composited in the online. That means one full-frame PNG
/// with an alpha channel per cue, laid out exactly as the viewer draws it, and a
/// list saying where each frame goes. `SubtitleFrameCompositor` already produces
/// precisely that image for DeckLink output and the burn-in path, so this reuses
/// it rather than inventing a second renderer that could drift from the preview.
///
/// The conform list is written twice because different rooms ask for different
/// things: a CMX3600 EDL (Resolve, Avid) and a CSV (spreadsheets, Baselight
/// scripts, QC).
public enum PNGSubtitleSequence {

    /// How the sequence should be rasterised.
    public struct Options {
        /// Output raster in pixels. Defaults to 1920×1080.
        public var frameSize: CGSize
        /// Rate the conform list's timecodes are expressed at.
        public var frameRate: FrameRate
        /// Look of the rendered text. Defaults to the cinema preset.
        public var appearance: SubtitleAppearance
        /// Vertical/horizontal defaults for cues without a custom position.
        public var display: SubtitleDisplaySettings
        /// Filename stem; each cue becomes `<stem>_0001.png`.
        public var baseName: String
        /// Reel name written into the EDL events.
        public var reelName: String

        public init(frameSize: CGSize = CGSize(width: 1920, height: 1080),
                    frameRate: FrameRate = .fps25,
                    appearance: SubtitleAppearance = .cinema,
                    display: SubtitleDisplaySettings = SubtitleDisplaySettings(),
                    baseName: String = "subtitle",
                    reelName: String = "SUBS") {
            self.frameSize = frameSize
            self.frameRate = frameRate
            self.appearance = appearance
            self.display = display
            self.baseName = baseName
            self.reelName = reelName
        }
    }

    /// One rendered cue and where it belongs.
    public struct Item {
        public let index: Int
        public let filename: String
        public let start: Timecode
        public let end: Timecode
        public let text: String
        public let png: Data
    }

    // MARK: - Rendering

    /// Render every cue in `track` that has visible text. Cues that render to
    /// nothing (empty text) are skipped rather than emitting a blank frame — a
    /// transparent PNG in a conform list is a silent mistake downstream.
    public static func render(track: Track, options: Options) -> [Item] {
        var items: [Item] = []
        for subtitle in track.subtitles {
            guard !subtitle.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            let effective = track.effectivePosition(for: subtitle)
            guard let image = SubtitleFrameCompositor.renderOverlay(
                    subtitle: subtitle,
                    effectiveVertical: effective.vertical,
                    effectiveHorizontal: effective.horizontal,
                    effectiveAlignment: effective.alignment,
                    appearance: options.appearance,
                    display: options.display,
                    pixelSize: options.frameSize),
                  let png = pngData(from: image)
            else { continue }

            let index = items.count + 1
            items.append(Item(
                index: index,
                filename: String(format: "%@_%04d.png", options.baseName, index),
                start: subtitle.startTime.converted(to: options.frameRate),
                end: subtitle.endTime.converted(to: options.frameRate),
                text: subtitle.plainText,
                png: png))
        }
        return items
    }

    /// PNG bytes for a rendered overlay, alpha preserved.
    static func pngData(from image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Conform lists

    /// CMX3600 EDL placing each PNG on a video track at its cue's timecode.
    ///
    /// Each event is a freeze frame (#88): a source of ONE frame, 00:00:00:00 to
    /// 00:00:00:01, held over the cue's record range by an M2 speed line of
    /// 000.0. The events used to ask each still for a source as long as its cue
    /// (00:00:00:00 to the cue's duration); a PNG lasts one frame, so Resolve
    /// refused to relink every event with "not enough source duration". The
    /// freeze-frame form was checked in Resolve before it was written here.
    public static func edl(items: [Item], options: Options) -> String {
        var lines = [
            "TITLE: \(options.baseName.uppercased())",
            "FCM: \(options.frameRate.isDropFrame ? "DROP FRAME" : "NON-DROP FRAME")",
        ]
        // Padded by hand: String(format:) ignores a width on %@, so "%-8@"
        // never padded, and a reel name under eight characters shifted every
        // column after it.
        let reel = String(options.reelName.uppercased().prefix(8))
            .padding(toLength: 8, withPad: " ", startingAt: 0)
        let srcIn = Timecode(totalFrames: 0, frameRate: options.frameRate)
        let srcOut = Timecode(totalFrames: 1, frameRate: options.frameRate)
        for item in items {
            // A cue shorter than a frame at the list's rate still gets one.
            let recOut = item.end.totalFrames > item.start.totalFrames
                ? item.end
                : Timecode(totalFrames: item.start.totalFrames + 1, frameRate: options.frameRate)
            lines.append(String(format: "%03d  %@ V     C        %@ %@ %@ %@",
                                item.index, reel as NSString,
                                srcIn.smpteString, srcOut.smpteString,
                                item.start.smpteString, recOut.smpteString))
            lines.append(String(format: "M2   %@       000.0                %@",
                                reel as NSString, srcIn.smpteString))
            lines.append("* FROM CLIP NAME: \(item.filename)")
            let oneLine = item.text.replacingOccurrences(of: "\n", with: " / ")
            lines.append("* COMMENT: \(oneLine)")
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Flat index of the sequence: file, in, out, duration, text.
    public static func csv(items: [Item], options: Options) -> String {
        func esc(_ s: String) -> String {
            let flat = s.replacingOccurrences(of: "\n", with: " / ")
            guard flat.contains(",") || flat.contains("\"") else { return flat }
            return "\"" + flat.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var lines = ["File,Number,In,Out,Duration (frames),Text"]
        for item in items {
            let dur = max(0, item.end.totalFrames - item.start.totalFrames)
            lines.append([
                esc(item.filename),
                String(item.index),
                item.start.smpteString,
                item.end.smpteString,
                String(dur),
                esc(item.text),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Every file the export writes: the PNGs plus both conform lists.
    public static func files(track: Track, options: Options) -> [ExportResult.ExportFile] {
        let items = render(track: track, options: options)
        var files = items.map { ExportResult.ExportFile(filename: $0.filename, data: $0.png) }
        files.append(.init(filename: "\(options.baseName).edl",
                           data: Data(edl(items: items, options: options).utf8)))
        files.append(.init(filename: "\(options.baseName).csv",
                           data: Data(csv(items: items, options: options).utf8)))
        return files
    }
}

// MARK: - Format registration

/// Registers the format handlers that live in AlphaSubRender because they need
/// the Core Text compositor, which AlphaSubFormats must not depend on.
///
/// Every entry point that calls `registerAllFormats()` must call this too, or
/// its registry is silently missing these formats — which is exactly what
/// happened: only AlphaSUB's `init()` registered the PNG sequence, so AlphaDCP
/// and every test saw a registry without it. `FormatRegistryCompletenessTests`
/// guards the pairing.
public func registerRenderFormats() {
    FormatRegistry.shared.registerExporter(PNGSequenceExporter.self)
}

/// Exposes the PNG sequence through the normal export menu and export sheet.
///
/// Lives in AlphaSubRender rather than AlphaSubFormats because it needs the
/// Core Text compositor, and Formats must not depend on the rendering stack.
/// Registered via `registerRenderFormats()`.
public enum PNGSequenceExporter: FormatExporter {
    public static let formatID = FormatID.png_sequence
    public static var formatName: String { String(localized: "PNG Sequence + EDL") }
    public static let fileExtension = "png"

    /// A PNG sequence is inherently multi-file; there is no single blob that
    /// means the same thing, so the single-file entry point is not supported.
    /// Callers go through `exportToFiles`, which every AlphaSub export path
    /// already uses.
    public static func export(_ tracks: [Track], options: ExportOptions?) throws -> Data {
        throw FormatError.fileWriteFailed("A PNG subtitle sequence is a folder of images with a conform list — export it to a folder rather than a single file.")
    }

    public static func exportToFiles(_ tracks: [Track], options: ExportOptions?) throws -> ExportResult {
        guard let track = tracks.first else {
            throw FormatError.fileWriteFailed("No subtitle track to export.")
        }
        let opts = options ?? ExportOptions()
        var render = PNGSubtitleSequence.Options()
        render.frameRate = opts.sourceFrameRate
            ?? track.frameRate
            ?? track.subtitles.first?.startTime.frameRate
            ?? .fps25
        render.frameSize = frameSize(from: opts.extra["png_frame_size"]) ?? render.frameSize
        // Every file in the sequence is numbered off one stem. The app passes
        // the name the operator typed in the save panel (`png_base_name`), so
        // the whole sequence — stills, EDL and CSV — carries that name rather
        // than only the first still being renamed to it afterwards (#74).
        let stem = opts.extra["png_base_name"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        render.baseName = sanitized(!stem.isEmpty ? stem
                                    : (track.name.isEmpty ? "subtitle" : track.name))
        render.reelName = String(render.baseName.uppercased().prefix(8))
        render.appearance = appearance(from: opts)
        render.display = display(from: opts)
        let out = PNGSubtitleSequence.files(track: track, options: render)
        guard out.count > 2 else {
            throw FormatError.fileWriteFailed("No subtitle in this track has any text to render.")
        }
        return ExportResult(files: out)
    }

    /// The look the stills are rendered with. The export dialog passes the
    /// document's own appearance as a JSON blob (`png_appearance`) so the PNGs
    /// match the viewer exactly (#55); the individual font/border fields
    /// remain as a fallback for callers that predate the blob. The background
    /// box is always suppressed: these frames are composited over picture.
    static func appearance(from opts: ExportOptions) -> SubtitleAppearance {
        if let blob = opts.extra["png_appearance"]?.data(using: .utf8),
           var a = try? JSONDecoder().decode(SubtitleAppearance.self, from: blob) {
            a.showBackground = false
            return a
        }
        var a = SubtitleAppearance.cinema
        if let name = opts.fontName, !name.isEmpty { a.fontName = name }
        if let size = opts.fontSize, size > 0 { a.fontSize = size }
        a.isBold = opts.boldFont
        if let w = opts.borderWidth {
            a.showBorder = w > 0
            a.borderWidth = min(8, max(0, w))
        }
        if let hex = opts.borderColor, let c = TextColor(hex: hex) {
            a.borderColor = Color(nsColor: NSColor(srgbRed: CGFloat(c.r) / 255.0,
                                                   green: CGFloat(c.g) / 255.0,
                                                   blue: CGFloat(c.b) / 255.0,
                                                   alpha: 1))
        }
        a.showBackground = false
        return a
    }

    /// Default positioning for cues without a custom position. Prefers the
    /// document's own display settings passed as the `png_display` JSON blob
    /// (#55); falls back to the lone `vPosition` field for older callers.
    static func display(from opts: ExportOptions) -> SubtitleDisplaySettings {
        if let blob = opts.extra["png_display"]?.data(using: .utf8),
           let d = try? JSONDecoder().decode(SubtitleDisplaySettings.self, from: blob) {
            return d
        }
        var d = SubtitleDisplaySettings()
        if let v = opts.vPosition {
            d = SubtitleDisplaySettings(vPosition: v,
                                        lineSpacing: d.lineSpacing,
                                        hPosition: d.hPosition)
        }
        return d
    }

    /// "1920x1080" → a size. Anything unparseable falls back to the default.
    private static func frameSize(from raw: String?) -> CGSize? {
        guard let raw else { return nil }
        let parts = raw.lowercased().split(separator: "x")
        guard parts.count == 2,
              let w = Double(parts[0]), let h = Double(parts[1]),
              w >= 16, h >= 16
        else { return nil }
        return CGSize(width: w, height: h)
    }

    private static func sanitized(_ name: String) -> String {
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "\\/:*?\"<>| "))
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "subtitle" : cleaned
    }
}
