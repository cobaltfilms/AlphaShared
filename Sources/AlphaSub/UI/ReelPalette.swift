import SwiftUI

// MARK: - One reel, one colour, in both applications
//
// A reel is the same object in AlphaDCP (where the package is built) and in
// AlphaSUB (where its subtitles are spotted), and a handoff moves the operator
// between the two several times an hour. Reel 3 being turquoise in one window
// and violet in the other makes them feel like two tools that happen to open
// the same file; the same turquoise in both makes them feel like one.
//
// So the ramp lives here — in the UI module both apps already share — and
// AlphaDCP's own palette defers to it rather than keeping a second copy.
//
// The hues are chosen against AlphaDCP's semantic colours, which are spoken
// for: picture green 109°, sound blue 209°, subtitle orange 29°, marker violet
// 269°, aux rose 343°, plus the conformance green/orange/red. Nothing here may
// read as one of those, or a reel block would look like a track or a verdict.
// Consecutive entries are ≥ 95° apart, so adjacent reels stay distinct even
// where a long feature wraps the ramp.
//
// Colour is never the only carrier of identity: every reel also shows its
// number (the timeline captions each band "R2", the reel rows carry a badge).

public enum ReelPalette {

    /// Values tuned for a dark surface — the waveform timeline is dark in both
    /// appearances, and `nsColor` adapts them for light chrome.
    private static let ramp: [(r: Double, g: Double, b: Double)] = [
        (0.20, 0.76, 0.76),  // cyan        180°
        (0.60, 0.80, 0.26),  // chartreuse   72°
        (0.38, 0.32, 0.88),  // indigo      246°
        (0.28, 0.80, 0.50),  // mint        151°
        (0.85, 0.30, 0.78),  // magenta     306°
    ]

    /// The raw components of the reel at `index`. Negative indices are safe;
    /// the ramp cycles, so the same index always yields the same colour.
    public static func components(_ index: Int) -> (r: Double, g: Double, b: Double) {
        ramp[((index % ramp.count) + ramp.count) % ramp.count]
    }

    /// The identity colour of the reel at `index`, adapted for the current
    /// appearance: the dark values verbatim, and in light appearance darkened
    /// ~15 % with slightly more saturation so a fill stays legible on white.
    public static func nsColor(_ index: Int) -> NSColor {
        let entry = components(index)
        return NSColor(name: nil) { appearance in
            let base = NSColor(red: entry.r, green: entry.g, blue: entry.b, alpha: 1)
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            guard !isDark, let rgb = base.usingColorSpace(.deviceRGB) else { return base }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return NSColor(hue: h, saturation: min(1, s * 1.08),
                           brightness: b * 0.85, alpha: a)
        }
    }

    public static func color(_ index: Int) -> Color { Color(nsColor: nsColor(index)) }

    // MARK: Timeline band
    //
    // Fixed (unadapted) CG colours: the waveform surface is dark whatever the
    // system appearance, so resolving these against it would wash them out.

    /// Wash behind a reel's span on the timeline.
    public static func bandFill(_ index: Int) -> CGColor {
        let e = components(index)
        return CGColor(red: e.r, green: e.g, blue: e.b, alpha: 0.10)
    }

    /// The line at a reel's first frame.
    public static func bandEdge(_ index: Int) -> CGColor {
        let e = components(index)
        return CGColor(red: e.r, green: e.g, blue: e.b, alpha: 0.80)
    }

    /// The "R2" caption — lifted towards white so small text stays readable
    /// over the waveform.
    public static func bandLabel(_ index: Int) -> NSColor {
        let e = components(index)
        return NSColor(red: min(1, e.r + 0.25), green: min(1, e.g + 0.25),
                       blue: min(1, e.b + 0.25), alpha: 0.95)
    }
}
