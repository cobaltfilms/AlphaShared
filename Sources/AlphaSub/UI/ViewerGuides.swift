import SwiftUI
import AppKit
import AlphaSubCore
import AlphaSubFormats
import AlphaSubScopes

// MARK: - What the viewer draws around the picture
//
// Three things an operator judging a master needs and neither app had:
//
//  • A background that is not black. A film with blanking — bars baked into the
//    picture — is indistinguishable from the letterbox the player itself adds
//    when both are black. Against grey the frame's real edge is visible, and
//    "is this blanked or is my player letterboxing it?" stops being a question.
//  • Subtitle line guides. Not margins: the two places the subtitle LINES
//    themselves land — the first line at its Vposition (percent up from the
//    bottom, exactly as the subtitle XML states it) and the second line one
//    line-height above it. That is the pair an operator checks a package
//    against, and reading it off a ruler held to the screen is what this
//    replaces.
//  • A ratio guide. The picture is 1.85 or 2.39 but the intended framing may be
//    something else, and 1.66 — which Resolve does not offer — is a European
//    delivery that comes up often enough to matter.
//
// Shared because both apps show the same picture: the settings live in
// UserDefaults under one set of keys, so a machine running both is set up once.

/// The colour the viewer paints behind the picture.
public enum ViewerBackground: String, CaseIterable, Sendable, Identifiable {
    case black
    case darkGrey
    case midGrey

    public var id: String { rawValue }

    public var color: Color {
        switch self {
        case .black:    return .black
        case .darkGrey: return Color(white: 0.18)
        case .midGrey:  return Color(white: 0.45)
        }
    }

    /// The same shade for the AppKit layers that paint the letterbox. Derived
    /// from one switch rather than a second literal: two definitions of "mid
    /// grey" would drift, and the seam would be visible on screen.
    public var nsColor: NSColor {
        switch self {
        case .black:    return .black
        case .darkGrey: return NSColor(white: 0.18, alpha: 1)
        case .midGrey:  return NSColor(white: 0.45, alpha: 1)
        }
    }

    public var label: String {
        switch self {
        case .black:    return String(localized: "Black")
        case .darkGrey: return String(localized: "Dark grey")
        case .midGrey:  return String(localized: "Mid grey")
        }
    }
}

/// A framing ratio the viewer can outline over the picture.
///
/// `1.66` is in the list deliberately: it is a standard European delivery and
/// DaVinci Resolve's guide list has no entry for it, so it is the one an
/// operator cannot check anywhere else.
public struct ViewerRatioGuide: Equatable, Hashable, Sendable, Identifiable {
    public let ratio: Double
    public let label: String

    public var id: String { label }

    public init(ratio: Double, label: String) {
        self.ratio = ratio
        self.label = label
    }

    public static let presets: [ViewerRatioGuide] = [
        ViewerRatioGuide(ratio: 1.33, label: "1.33"),
        ViewerRatioGuide(ratio: 1.66, label: "1.66"),
        ViewerRatioGuide(ratio: 1.78, label: "1.78"),
        ViewerRatioGuide(ratio: 1.85, label: "1.85"),
        ViewerRatioGuide(ratio: 1.90, label: "1.90"),
        ViewerRatioGuide(ratio: 2.00, label: "2.00"),
        ViewerRatioGuide(ratio: 2.35, label: "2.35"),
        ViewerRatioGuide(ratio: 2.39, label: "2.39"),
    ]

    public static func preset(labelled label: String) -> ViewerRatioGuide? {
        presets.first { $0.label == label }
    }

    /// The label the settings store when the ratio is the operator's own.
    ///
    /// A sentinel rather than the number itself, so the picker has something
    /// stable to select while the field is being typed into — a half-typed
    /// "2." must not read as "no guide".
    public static let customLabel = "custom"

    /// A guide for a ratio that is not in the list.
    ///
    /// The preset list is the ratios that come up often enough to name; it was
    /// never meant to be exhaustive, and a delivery spec can ask for anything.
    /// Clamped to the range a projected image can plausibly be, because the
    /// field accepts free text and a 0 would divide the picture by zero.
    public static func custom(ratio: Double) -> ViewerRatioGuide {
        let r = min(max(ratio, 1.0), 4.0)
        return ViewerRatioGuide(ratio: r, label: String(format: "%.2f", r))
    }
}

/// Viewer guide preferences, shared by both apps through UserDefaults.
@MainActor
public final class ViewerGuideSettings: ObservableObject {

    public static let shared = ViewerGuideSettings()

    private enum Key {
        static let background = "alphasub.viewer.background"
        static let safeAreaOn = "alphasub.viewer.subtitleSafeArea"
        static let firstLine = "alphasub.viewer.subtitleFirstLinePercent"
        static let lineHeight = "alphasub.viewer.subtitleLineHeightPercent"
        static let ratioGuide = "alphasub.viewer.ratioGuide"
        static let ratioDims = "alphasub.viewer.ratioGuideDims"
        static let actionSafe = "alphasub.viewer.actionSafe"
        static let titleSafe = "alphasub.viewer.titleSafe"
        static let customRatio = "alphasub.viewer.ratioGuideCustom"
        static let ratioShown = "alphasub.viewer.ratioGuideShown"
    }

    /// Whether the framing guide also decides where subtitles are laid out.
    /// Set by the app at launch: AlphaSUB places its cues inside the framing
    /// (a 2.39 film in a 1.78 master), AlphaDCP keeps the guide a guide. The
    /// settings view says which, because the two promises are opposite.
    public static var framingPlacesSubtitles = false

    private let defaults: UserDefaults

    /// What is painted behind the picture.
    @Published public var background: ViewerBackground {
        didSet { defaults.set(background.rawValue, forKey: Key.background) }
    }

    /// Draw the subtitle line guides.
    @Published public var showsSubtitleSafeArea: Bool {
        didSet { defaults.set(showsSubtitleSafeArea, forKey: Key.safeAreaOn) }
    }

    /// Where the FIRST (bottom) subtitle line sits: percent of the picture
    /// height, measured up from the bottom edge. This is the subtitle XML's
    /// own `Vposition` with `Valign="bottom"`, which is why it is stated the
    /// same way rather than as a margin.
    @Published public var firstLinePercent: Double {
        didSet { defaults.set(firstLinePercent, forKey: Key.firstLine) }
    }

    /// Distance from the first line to the second, as a percentage of the
    /// picture height — the line height a two-line cue is laid out with. The
    /// second guide is drawn that far above the first.
    @Published public var lineHeightPercent: Double {
        didSet { defaults.set(lineHeightPercent, forKey: Key.lineHeight) }
    }

    /// What the LOADED FILE actually does — the majority first-line position
    /// and line spacing measured off its cues, or nil when nothing is loaded
    /// or the cues carry no positions.
    ///
    /// Deliberately NOT persisted and deliberately NOT applied on its own. The
    /// guides are the operator's own reference — the house standard they are
    /// checking the file against — so a file must never silently move them.
    /// But a guide the operator had to guess a number for is a guide that
    /// contradicts a correct picture and reads as a rendering bug: a DCP whose
    /// lines sit 7 % apart drawn against a guide left at 6 % looks like the
    /// second line is misplaced when it is exactly where the file put it.
    /// Showing the file's own numbers, with one click to adopt them, is what
    /// makes the guide trustworthy.
    @Published public var measured: MeasuredLayout?

    /// The first-line position and line spacing a file declares, in the same
    /// units as `firstLinePercent` / `lineHeightPercent`.
    public struct MeasuredLayout: Equatable, Sendable {
        public var firstLinePercent: Double?
        public var lineHeightPercent: Double?

        public init(firstLinePercent: Double? = nil, lineHeightPercent: Double? = nil) {
            self.firstLinePercent = firstLinePercent
            self.lineHeightPercent = lineHeightPercent
        }

        public var isEmpty: Bool {
            firstLinePercent == nil && lineHeightPercent == nil
        }
    }

    /// Whether the file says something the guides are not already set to.
    /// A field the file is silent about never counts as different.
    public var measuredDiffersFromGuides: Bool {
        guard let measured else { return false }
        if let f = measured.firstLinePercent, abs(f - firstLinePercent) > 0.05 { return true }
        if let l = measured.lineHeightPercent, abs(l - lineHeightPercent) > 0.05 { return true }
        return false
    }

    /// Move the guides onto the file's own numbers, field by field.
    public func adoptMeasured() {
        guard let measured else { return }
        if let f = measured.firstLinePercent { firstLinePercent = f }
        if let l = measured.lineHeightPercent { lineHeightPercent = l }
    }

    /// Label of the ratio being outlined, or nil for none. Stored by label
    /// rather than by number so a stored preference cannot drift when the
    /// preset list gains an entry.
    @Published public var ratioGuideLabel: String? {
        didSet { defaults.set(ratioGuideLabel, forKey: Key.ratioGuide) }
    }

    /// Dim the picture outside the ratio (what a projector's masking would
    /// hide), rather than only outlining it.
    @Published public var ratioGuideDims: Bool {
        didSet { defaults.set(ratioGuideDims, forKey: Key.ratioDims) }
    }

    /// SMPTE RP 218 action safe — 93% of the picture. Nothing essential may
    /// fall outside it.
    @Published public var showsActionSafe: Bool {
        didSet { defaults.set(showsActionSafe, forKey: Key.actionSafe) }
    }

    /// RP 218 title safe — 90%. Where titles and graphics belong.
    ///
    /// Both are measured against the RATIO the operator is checking, not
    /// against the container: a title placed "safely" inside 2048x1080 on a
    /// Scope package sits in the letterbox bar, which is exactly the mistake
    /// a safe-area guide exists to prevent. `ViewerGuidesGeometry.ratioRect`
    /// is what the subtitle lines already use, for the same reason.
    @Published public var showsTitleSafe: Bool {
        didSet { defaults.set(showsTitleSafe, forKey: Key.titleSafe) }
    }

    /// The operator's own framing ratio, used when `ratioGuideLabel` is the
    /// custom sentinel. Kept even while a preset is selected, so switching to
    /// Custom and back does not lose the number that was typed.
    @Published public var customRatio: Double {
        didSet { defaults.set(customRatio, forKey: Key.customRatio) }
    }

    /// Draw the framing guide. Off keeps it defined — and, where the app
    /// places subtitles by it, still doing that — without drawing it.
    @Published public var showsRatioGuide: Bool {
        didSet { defaults.set(showsRatioGuide, forKey: Key.ratioShown) }
    }

    public var ratioGuide: ViewerRatioGuide? {
        guard let label = ratioGuideLabel else { return nil }
        if label == ViewerRatioGuide.customLabel {
            return ViewerRatioGuide.custom(ratio: customRatio)
        }
        return ViewerRatioGuide.preset(labelled: label)
    }

    /// Whether the framing guide is the custom one — what the settings view
    /// shows its numeric field for.
    public var usesCustomRatio: Bool {
        ratioGuideLabel == ViewerRatioGuide.customLabel
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        background = (defaults.string(forKey: Key.background)
            .flatMap(ViewerBackground.init(rawValue:))) ?? .black
        showsSubtitleSafeArea = defaults.bool(forKey: Key.safeAreaOn)
        // 8 % up from the bottom and a 6.5 % line height are ordinary DCP
        // subtitle values — a starting point, not a rule, which is why both are
        // editable.
        let first = defaults.double(forKey: Key.firstLine)
        firstLinePercent = first > 0 ? first : 8
        let height = defaults.double(forKey: Key.lineHeight)
        lineHeightPercent = height > 0 ? height : 6.5
        ratioGuideLabel = defaults.string(forKey: Key.ratioGuide)
        ratioGuideDims = defaults.object(forKey: Key.ratioDims) as? Bool ?? true
        showsActionSafe = defaults.bool(forKey: Key.actionSafe)
        showsTitleSafe = defaults.bool(forKey: Key.titleSafe)
        showsRatioGuide = defaults.object(forKey: Key.ratioShown) as? Bool ?? true
        // 1.90 is the full DCI container: a sensible thing for the field to
        // start at, and not one of the ratios anyone reaches for a custom
        // guide to get.
        let custom = defaults.double(forKey: Key.customRatio)
        customRatio = custom > 0 ? custom : 1.90
    }
}

// MARK: - The overlay

/// Draws the ratio guide and the subtitle-safe lines over a picture.
///
/// Takes the same geometry inputs as the subtitle overlay and resolves them
/// with `DCPOverlayGeometry.pictureRect`, so the guides and the cues are
/// measured against exactly the same rectangle — a safe line that disagreed
/// with where the subtitles actually land would be worse than no line at all.
public struct ViewerGuidesOverlay: View {
    @ObservedObject private var settings: ViewerGuideSettings
    private let storedPictureSize: CGSize?
    private let activePictureSize: CGSize?
    private let videoAspect: CGFloat?
    /// The area the subtitles are actually laid out in, as insets in video
    /// pixels — when the host passes it, the line guides are measured against
    /// it, so they can never disagree with where the cues land.
    private let subtitleArea: (insets: PlayerMath.ActivePictureInsets, naturalSize: CGSize)?

    public init(settings: ViewerGuideSettings = .shared,
                storedPictureSize: CGSize? = nil,
                activePictureSize: CGSize? = nil,
                videoAspect: CGFloat? = nil,
                subtitleInsets: PlayerMath.ActivePictureInsets? = nil,
                naturalSize: CGSize? = nil) {
        self.settings = settings
        self.storedPictureSize = storedPictureSize
        self.activePictureSize = activePictureSize
        self.videoAspect = videoAspect
        if let subtitleInsets, let naturalSize, naturalSize.width > 1, naturalSize.height > 1 {
            self.subtitleArea = (subtitleInsets, naturalSize)
        } else {
            self.subtitleArea = nil
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let picture = DCPOverlayGeometry.pictureRect(in: geo.size,
                                                         storedPictureSize: storedPictureSize,
                                                         activePictureSize: activePictureSize,
                                                         videoAspect: videoAspect)
            if picture.width > 1, picture.height > 1 {
                ZStack(alignment: .topLeading) {
                    if let guide = settings.ratioGuide, settings.showsRatioGuide {
                        ratioGuide(guide, in: picture)
                    }
                    if settings.showsSubtitleSafeArea {
                        if let area = subtitleArea {
                            subtitleLineGuides(in: PlayerMath.activeRect(picture: picture, insets: area.insets,
                                                                         videoNaturalSize: area.naturalSize))
                        } else {
                            subtitleLineGuides(in: ViewerGuidesGeometry.ratioRect(
                                in: picture, ratio: settings.ratioGuide?.ratio))
                        }
                    }
                    if settings.showsActionSafe || settings.showsTitleSafe {
                        safeAreaGuides(in: ViewerGuidesGeometry.ratioRect(
                            in: picture, ratio: settings.ratioGuide?.ratio))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: Ratio

    @ViewBuilder
    private func ratioGuide(_ guide: ViewerRatioGuide, in picture: CGRect) -> some View {
        let target = ViewerGuidesGeometry.ratioRect(in: picture, ratio: guide.ratio)
        ZStack(alignment: .topLeading) {
            if settings.ratioGuideDims {
                // The masked area, drawn as what a projector's masking would
                // hide. Opaque rather than tinted: the point is to see the
                // framing as it will be seen, not to see through it.
                ForEach(Array(ViewerGuidesGeometry.masks(picture: picture, target: target).enumerated()),
                        id: \.offset) { _, rect in
                    Rectangle()
                        .fill(.black.opacity(0.82))
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
            Rectangle()
                .strokeBorder(.white.opacity(0.75), lineWidth: 1)
                .frame(width: target.width, height: target.height)
                .offset(x: target.minX, y: target.minY)
            Text(guide.label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                .offset(x: target.minX + 4, y: target.minY + 4)
        }
    }

    // MARK: Subtitle lines

    @ViewBuilder
    private func subtitleLineGuides(in rect: CGRect) -> some View {
        let lines = ViewerGuidesGeometry.subtitleLines(
            in: rect,
            firstLinePercent: settings.firstLinePercent,
            lineHeightPercent: settings.lineHeightPercent)
        ZStack(alignment: .topLeading) {
            line(y: lines.first, x: rect.minX, width: rect.width,
                 label: String(format: "1 · %.1f%%", settings.firstLinePercent), above: true)
            line(y: lines.second, x: rect.minX, width: rect.width,
                 label: String(format: "2 · %.1f%%",
                               settings.firstLinePercent + settings.lineHeightPercent),
                 above: true)
        }
    }

    // MARK: Action / title safe

    @ViewBuilder
    private func safeAreaGuides(in rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            if settings.showsActionSafe,
               let action = SafeAreaGuides.rect(for: .actionSafe, in: rect) {
                safeBox(action, label: String(localized: "Action"), opacity: 0.35, labelAtTop: true)
            }
            if settings.showsTitleSafe,
               let title = SafeAreaGuides.rect(for: .titleSafe, in: rect) {
                // At the BOTTOM. The two boxes are 3 % apart across the whole
                // frame, so their top-left corners are a few points from each
                // other and the labels landed on top of one another — legible
                // as neither word.
                safeBox(title, label: String(localized: "Title"), opacity: 0.6, labelAtTop: false)
            }
        }
    }

    @ViewBuilder
    private func safeBox(_ box: CGRect, label: String,
                         opacity: Double, labelAtTop: Bool) -> some View {
        Rectangle()
            .strokeBorder(.white.opacity(opacity), lineWidth: 1)
            .frame(width: box.width, height: box.height)
            .offset(x: box.minX, y: box.minY)
        Text(label)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(min(1, opacity + 0.3)))
            .padding(.horizontal, 3)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 2))
            .offset(x: box.minX + 4, y: labelAtTop ? box.minY + 3 : box.maxY - 15)
    }

    @ViewBuilder
    private func line(y: CGFloat, x: CGFloat, width: CGFloat,
                      label: String, above: Bool) -> some View {
        Rectangle()
            .fill(.yellow.opacity(0.55))
            .frame(width: width, height: 1)
            .offset(x: x, y: y)
        Text(label)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.yellow.opacity(0.9))
            .padding(.horizontal, 3)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 2))
            .offset(x: x + 4, y: above ? y - 14 : y + 3)
    }
}

// MARK: - Pure geometry (testable without a view)

public enum ViewerGuidesGeometry {

    /// The largest rectangle of `ratio` that fits inside `picture`, centred.
    /// A nil ratio is the picture itself — the guides then follow the frame.
    public static func ratioRect(in picture: CGRect, ratio: Double?) -> CGRect {
        guard let ratio, ratio > 0, picture.width > 1, picture.height > 1 else { return picture }
        let pictureRatio = picture.width / picture.height
        if pictureRatio > ratio {
            // Wider than the target: bars left and right.
            let w = picture.height * ratio
            return CGRect(x: picture.midX - w / 2, y: picture.minY,
                          width: w, height: picture.height)
        }
        // Taller than the target: bars top and bottom.
        let h = picture.width / ratio
        return CGRect(x: picture.minX, y: picture.midY - h / 2,
                      width: picture.width, height: h)
    }

    /// The parts of `picture` outside `target` — what masking would hide.
    /// Empty when the two match, so a ratio equal to the picture draws nothing.
    public static func masks(picture: CGRect, target: CGRect) -> [CGRect] {
        var rects: [CGRect] = []
        let epsilon: CGFloat = 0.5
        if target.minY - picture.minY > epsilon {
            rects.append(CGRect(x: picture.minX, y: picture.minY,
                                width: picture.width, height: target.minY - picture.minY))
        }
        if picture.maxY - target.maxY > epsilon {
            rects.append(CGRect(x: picture.minX, y: target.maxY,
                                width: picture.width, height: picture.maxY - target.maxY))
        }
        if target.minX - picture.minX > epsilon {
            rects.append(CGRect(x: picture.minX, y: target.minY,
                                width: target.minX - picture.minX, height: target.height))
        }
        if picture.maxX - target.maxX > epsilon {
            rects.append(CGRect(x: target.maxX, y: target.minY,
                                width: picture.maxX - target.maxX, height: target.height))
        }
        return rects
    }

    /// Where the two subtitle lines sit inside `rect`.
    ///
    /// Both are measured UP from the bottom edge, which is how a subtitle
    /// document states `Vposition` against `Valign="bottom"`: the first line at
    /// its own percentage, the second one line-height further up. Stating the
    /// second as "first + line height" rather than as its own percentage is
    /// what keeps the pair meaning the same thing as the XML.
    public static func subtitleLines(in rect: CGRect,
                                     firstLinePercent: Double,
                                     lineHeightPercent: Double) -> (first: CGFloat, second: CGFloat) {
        let first = rect.maxY - rect.height * CGFloat(firstLinePercent) / 100
        let second = first - rect.height * CGFloat(lineHeightPercent) / 100
        return (first: first, second: second)
    }

    /// The area subtitles are laid out in, as insets in video pixels: the
    /// active picture the operator marked (`explicit` — bars baked into the
    /// frame) intersected with the framing guide's rectangle.
    ///
    /// A 2.39 film delivered in a 1.78 master was captioned against the full
    /// frame, so its first line sat half in the black bar. With a 2.39 guide
    /// the frame is inset by the bars the guide implies — 138 lines top and
    /// bottom at 1920×1080 — and the cue lands in the picture. The framing is
    /// worked out in display space (`displayAspect`), so an anamorphic raster
    /// gets the same guide it is shown with, then converted to pixels.
    /// A guide within 1 % of the frame's own ratio implies no bars.
    public static func subtitleInsets(explicit: PlayerMath.ActivePictureInsets,
                                      framingRatio: Double?,
                                      naturalSize: CGSize,
                                      displayAspect: CGFloat?) -> PlayerMath.ActivePictureInsets {
        guard let ratio = framingRatio, ratio > 0,
              naturalSize.width > 1, naturalSize.height > 1 else { return explicit }
        let aspect = Double((displayAspect ?? 0) > 0 ? displayAspect! : naturalSize.width / naturalSize.height)
        guard abs(aspect - ratio) / ratio >= 0.01 else { return explicit }
        var framing = PlayerMath.ActivePictureInsets()
        if aspect > ratio {
            // A narrower framing: bars left and right.
            let side = Int((Double(naturalSize.width) * (1 - ratio / aspect) / 2).rounded())
            framing.left = side; framing.right = side
        } else {
            // A wider framing: bars top and bottom.
            let side = Int((Double(naturalSize.height) * (1 - aspect / ratio) / 2).rounded())
            framing.top = side; framing.bottom = side
        }
        return PlayerMath.ActivePictureInsets(top: max(explicit.top, framing.top),
                                              bottom: max(explicit.bottom, framing.bottom),
                                              left: max(explicit.left, framing.left),
                                              right: max(explicit.right, framing.right))
    }
}
