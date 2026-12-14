import SwiftUI
import AppKit

// MARK: - The scope panel
//
// Each instrument is one bitmap plus a graticule drawn over it. The graticule
// is what makes a scope readable — a trace with no reference lines says
// "bright" where a graticule says "100%, which will clip" — so it is drawn
// from the same constants the instrument measures against rather than eyeballed
// to look like the picture, and it carries its numbers.
//
// The look follows what the instruments people trust have in common (Resolve,
// Final Cut, OmniScope, ScopeBox, and the hardware they copy): a trace whose
// brightness is the operator's to set, a graticule dimmed separately from it,
// a black panel (see `ScopePalette.background`), and numbers in a gutter
// beside the trace instead of on top of it.

public struct VideoScopesView<Trailing: View>: View {

    @ObservedObject public var monitor: ScopeMonitor
    @State private var showingSettings = false
    /// Width of the controls in the corner, measured, so the last title row
    /// can leave exactly that much room for them.
    @State private var controlsWidth: CGFloat = 24
    /// Height the instruments are given, measured: the vectorscope panel's
    /// shape follows from it.
    @State private var instrumentsHeight: CGFloat = 0
    private let trailing: Trailing

    /// `trailing` is the host's own control for the strip (a tear-off
    /// button): it is drawn next to the settings button, in the title row.
    public init(monitor: ScopeMonitor, @ViewBuilder trailing: () -> Trailing) {
        self.monitor = monitor
        self.trailing = trailing()
    }

    public var body: some View {
        // The settings button stays outside whatever the instruments do, and
        // the instruments scroll sideways when the pane is too narrow for
        // them. Three scopes side by side are wider than a narrow centre
        // pane: they used to push the whole pane wider than its place, which
        // clipped the transport and the timeline on both sides and put this
        // button — the only way to turn a scope back off — out of reach.
        //
        // The controls sit IN the title row, at its far end, not in a column
        // of their own beside the instruments: a column cost every instrument
        // its width for the whole height of the strip, to hold two small
        // buttons at the top.
        ZStack(alignment: .topTrailing) {
            ViewThatFits(in: .horizontal) {
                // Fits as soon as every instrument has its smallest useful
                // width, and is then given the whole pane. Asked for its
                // natural width instead, the strip preferred to scroll — and
                // hid most of the histogram — in a pane it could have shared
                // out.
                instruments.frame(idealWidth: narrowestUsefulWidth)
                ScopeOverflowScroller { instruments }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { instrumentsHeight = $0 }
            // Both buttons in one box of one size, the host's included: the
            // settings glyph was drawn at 11 pt beside a tear-off button at
            // the system's 13, in a capsule that only padded its leading edge.
            HStack(spacing: ScopeControls.spacing) {
                settingsButton
                trailing
                    .font(ScopeControls.iconFont)
                    .frame(minWidth: ScopeControls.buttonSide, minHeight: ScopeControls.buttonSide)
            }
            .padding(.horizontal, ScopeControls.platePadding)
            .padding(.vertical, ScopeControls.platePadding)
            // Scrolled, a title can pass underneath: the plate is opaque
            // enough to hide it, and outlined as the instruments are.
            .background(ScopePalette.controlPlate, in: Capsule())
            .overlay(Capsule().strokeBorder(ScopePalette.panelBorder, lineWidth: 1))
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { controlsWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in controlsWidth = width }
            })
        }
        .padding(8)
    }

    /// The least width at which all the shown instruments are still readable:
    /// the sum of the minimums their displays declare, plus the gaps.
    private var narrowestUsefulWidth: CGFloat {
        let c = monitor.configuration
        var widths: [CGFloat] = []
        if c.showsWaveform { widths.append(230) }
        if c.showsVectorscope { widths.append(120) }
        if c.showsHistogram { widths.append(110) }
        return widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * 10
    }

    /// Which instrument is drawn last, and so shares its title row with the
    /// controls.
    private enum Instrument { case waveform, vectorscope, histogram }
    private var lastInstrument: Instrument? {
        let c = monitor.configuration
        if c.showsHistogram { return .histogram }
        if c.showsVectorscope { return .vectorscope }
        return c.showsWaveform ? .waveform : nil
    }
    private func titleInset(_ instrument: Instrument) -> CGFloat {
        lastInstrument == instrument ? controlsWidth + ScopeControls.gapToTitle : 0
    }

    private var instruments: some View {
        let configuration = monitor.configuration
        return HStack(alignment: .top, spacing: 10) {
            if configuration.showsWaveform {
                ScopePanel(title: waveformTitle, titleInset: titleInset(.waveform),
                           titleYieldsToAccessory: true,
                           accessory: { peakReadout }) {
                    WaveformDisplay(image: monitor.waveform,
                                    mode: configuration.waveformMode,
                                    scale: configuration.waveformScale,
                                    graticule: configuration.graticuleBrightness)
                }
            }
            if configuration.showsVectorscope {
                ScopePanel(title: configuration.zoomsVectorscope
                            ? String(localized: "Vectorscope ×2")
                            : String(localized: "Vectorscope"),
                           titleInset: titleInset(.vectorscope),
                           accessory: { EmptyView() }) {
                    VectorscopeDisplay(image: monitor.vectorscope,
                                       zoom: configuration.zoomsVectorscope ? 2 : 1,
                                       graticule: configuration.graticuleBrightness)
                        .aspectRatio(1, contentMode: .fit)
                }
                // The scope is a square as tall as the strip; the panel is
                // exactly as wide as that square, and the instruments beside
                // it take the rest. Left flexible, it claimed a share of the
                // width it then left empty beside the square.
                .aspectRatio(vectorscopePanelRatio, contentMode: .fit)
            }
            if configuration.showsHistogram {
                ScopePanel(title: String(localized: "Histogram"),
                           titleInset: titleInset(.histogram), accessory: { EmptyView() }) {
                    HistogramDisplay(channels: monitor.histogram,
                                     graticule: configuration.graticuleBrightness)
                }
            }
        }
    }

    /// Width over height of the vectorscope panel in a strip this tall.
    private var vectorscopePanelRatio: CGFloat {
        Self.vectorscopePanelRatio(height: instrumentsHeight)
    }

    /// The panel is the square plus the title row above it (the controls
    /// plate's height and the gap under it): `height` tall, as wide as the
    /// square. A constant fitted only the 164 pt of the docked strip, and left
    /// a gap beside the square in a taller torn-off window.
    static func vectorscopePanelRatio(height: CGFloat) -> CGFloat {
        let titleRow = ScopeControls.plateHeight + ScopeControls.gapToInstrument
        // Not measured yet, or too short to hold a square: square it.
        guard height > titleRow + 1 else { return 1 }
        return (height - titleRow) / height
    }

    private var waveformTitle: String {
        switch monitor.configuration.waveformMode {
        case .luma: return String(localized: "Waveform")
        case .rgbOverlay: return String(localized: "RGB Waveform")
        case .parade: return String(localized: "RGB Parade")
        }
    }

    private var peakReadout: some View {
        ScopePeakReadout(mode: monitor.configuration.waveformMode,
                         peak: monitor.peak, peakLuma: monitor.peakLuma)
    }

    // MARK: Settings

    private var settingsButton: some View {
        Button { showingSettings.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
                .font(ScopeControls.iconFont)
                .frame(width: ScopeControls.buttonSide, height: ScopeControls.buttonSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(String(localized: "Scope settings: brightness, graticule, which scopes are shown"))
        // Its own view, observing the monitor: a popover is hosted apart from
        // the strip, and content built inside the strip's body only learns
        // of a change when the strip is redrawn.
        .popover(isPresented: $showingSettings, arrowEdge: .trailing) {
            ScopeSettingsPanel(monitor: monitor)
        }
    }
}

/// The scope settings. Observes the monitor that publishes them, so every
/// control reads the value as it is now, and every move reaches the
/// instruments through the same object.
struct ScopeSettingsPanel: View {
    @ObservedObject var monitor: ScopeMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledSlider(title: String(localized: "Trace brightness"),
                          value: $monitor.configuration.traceBrightness,
                          range: ScopeMonitor.Configuration.traceBrightnessRange,
                          reset: 0)
            LabeledSlider(title: String(localized: "Graticule"),
                          value: $monitor.configuration.graticuleBrightness,
                          range: 0...1, reset: 0.6)
            Divider()
            Toggle(String(localized: "Waveform"), isOn: $monitor.configuration.showsWaveform)
            Picker(String(localized: "Mode"), selection: $monitor.configuration.waveformMode) {
                Text("RGB Parade").tag(ScopeWaveform.Mode.parade)
                Text("RGB Waveform").tag(ScopeWaveform.Mode.rgbOverlay)
                Text("Luma").tag(ScopeWaveform.Mode.luma)
            }
            .disabled(!monitor.configuration.showsWaveform)
            Picker(String(localized: "Scale"), selection: $monitor.configuration.waveformScale) {
                Text("Percent").tag(ScopeMonitor.Configuration.WaveformScale.percent)
                Text("12-bit code values").tag(ScopeMonitor.Configuration.WaveformScale.codeValue12)
            }
            .disabled(!monitor.configuration.showsWaveform)
            Divider()
            Toggle(String(localized: "Vectorscope"), isOn: $monitor.configuration.showsVectorscope)
            Toggle(String(localized: "In the picture's colours"),
                   isOn: $monitor.configuration.colourisesVectorscope)
                .disabled(!monitor.configuration.showsVectorscope)
            Toggle(String(localized: "Zoom ×2"), isOn: $monitor.configuration.zoomsVectorscope)
                .disabled(!monitor.configuration.showsVectorscope)
            Divider()
            Toggle(String(localized: "Histogram"), isOn: $monitor.configuration.showsHistogram)
            Text("The scopes measure the picture as it is displayed, not the package's X′Y′Z′ code values.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
        .padding(14)
        .frame(width: 270)
    }
}

/// The strip's controls: one box size for every button in it, the plate
/// around them, and the room left between them and the instruments.
enum ScopeControls {
    static let buttonSide: CGFloat = 20
    static let iconFont = Font.system(size: 12, weight: .medium)
    static let spacing: CGFloat = 4
    static let platePadding: CGFloat = 2
    /// Height of the plate, and so of every instrument's title row: the
    /// controls sit in that row, and the instruments start below it.
    static var plateHeight: CGFloat { buttonSide + platePadding * 2 }
    /// Between the plate and the title it shares a row with.
    static let gapToTitle: CGFloat = 10
    /// Between a title row and the instrument under it.
    static let gapToInstrument: CGFloat = 6
}

/// A titled slider that goes back to its default on a double-click of its name.
private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let reset: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .onTapGesture(count: 2) { value = reset }
                .help(String(localized: "Double-click to reset"))
            Slider(value: $value, in: range)
        }
    }
}

// MARK: - Peak readout

/// The largest value the frame reached — the clipping readout a subsampled
/// trace cannot be trusted for. Amber at the ceiling. It reads what the
/// waveform beside it draws: one luma figure for the luma trace, the three
/// channels for the parade and the overlay.
///
/// Every figure keeps the width of "100" whatever it shows. The readout sits
/// in a title row, and when the strip scrolls its instruments are laid out at
/// their own widths: a figure going from two digits to three must not be able
/// to move anything.
struct ScopePeakReadout: View {
    let mode: ScopeWaveform.Mode
    let peak: (r: Float, g: Float, b: Float)
    let peakLuma: Float

    var body: some View {
        HStack(spacing: 6) {
            switch mode {
            case .luma:
                value("Y", peakLuma, Color.white)
            case .rgbOverlay, .parade:
                value("R", peak.r, ScopePalette.red)
                value("G", peak.g, ScopePalette.green)
                value("B", peak.b, ScopePalette.blue)
            }
        }
        .fixedSize()
        .help(mode == .luma
              ? String(localized: "The highest luma any pixel reaches in this frame, in percent. Amber means it touches 100%.")
              : String(localized: "The highest value each channel reaches in this frame, in percent. Amber means it touches 100%."))
    }

    /// What the readout prints for a value: whole percent, held inside 0…100.
    static func text(for value: Float) -> String {
        String(format: "%.0f", Double(min(max(value, 0), 1)) * 100)
    }

    static func isClipped(_ value: Float) -> Bool { value >= 0.999 }

    private func value(_ name: String, _ value: Float, _ colour: Color) -> some View {
        HStack(spacing: 2) {
            Text(verbatim: name).foregroundStyle(colour.opacity(0.9))
            Text(verbatim: "100")
                .hidden()
                .overlay(alignment: .trailing) {
                    Text(verbatim: Self.text(for: value))
                        .foregroundStyle(Self.isClipped(value) ? Color.orange : Color.white.opacity(0.7))
                        .fixedSize()
                }
        }
        .font(.system(size: 9, weight: .medium).monospacedDigit())
        .lineLimit(1)
    }
}

// MARK: - Scrolling when the pane is too narrow

/// The instruments, scrolling sideways, with a sign at each edge where some of
/// them are out of view. Without it a strip showing a waveform and a
/// vectorscope looks complete, and the histogram that was switched on is
/// simply nowhere.
struct ScopeOverflowScroller<Content: View>: View {
    @ViewBuilder var content: Content
    /// The instruments' frame in the scroll view's coordinates, and the
    /// scroll view's own width: between them, what is out of view.
    @State private var contentFrame = CGRect.zero
    @State private var viewportWidth: CGFloat = 0

    var body: some View {
        let hidden = ScopeOverflow.hidden(content: contentFrame, viewport: viewportWidth)
        return ScrollView(.horizontal, showsIndicators: false) {
            content
                // Asked of AppKit, not of SwiftUI's geometry: a scroll moves
                // the clip view's bounds and lays nothing out again, so a
                // frame read through a named coordinate space was measured
                // once and never again — the hint showed "more to the right"
                // and went on saying so at the far end.
                .background(ScopeScrollObserver { contentFrame = $0 })
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        // The instruments fade out towards an edge that hides more of them —
        // whatever the pane behind is painted in — and a chevron says which
        // way.
        .mask(ScopeOverflow.Fade(hidden: hidden))
        .overlay(alignment: .leading) { chevron("chevron.compact.left", shown: hidden.leading) }
        .overlay(alignment: .trailing) { chevron("chevron.compact.right", shown: hidden.trailing) }
    }

    private func chevron(_ name: String, shown: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.6))
            .shadow(color: .black.opacity(0.6), radius: 2)
            .opacity(shown ? 1 : 0)
            .animation(.easeInOut(duration: 0.15), value: shown)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Reports the scrolled content's frame in its scroll view's visible area —
/// `minX` goes negative as it is scrolled — every time the clip view moves or
/// either of them is resized.
private struct ScopeScrollObserver: NSViewRepresentable {
    let report: (CGRect) -> Void

    func makeNSView(context: Context) -> Probe { Probe(report: report) }
    func updateNSView(_ view: Probe, context: Context) { view.report = report }

    final class Probe: NSView {
        var report: (CGRect) -> Void
        nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []

        init(report: @escaping (CGRect) -> Void) {
            self.report = report
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard window != nil, let scroll = enclosingScrollView else { return }
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
                tokens.append(NotificationCenter.default.addObserver(
                    forName: name, object: clip, queue: .main) { [weak self] _ in self?.measure() })
            }
            measure()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            measure()
        }

        private func measure() {
            guard let clip = enclosingScrollView?.contentView else { return }
            let visible = clip.documentVisibleRect
            // This view backs the content, so its width is the content's.
            let frame = CGRect(x: -visible.minX, y: 0, width: bounds.width, height: bounds.height)
            DispatchQueue.main.async { [weak self] in self?.report(frame) }
        }
    }
}

enum ScopeOverflow {
    struct Hidden: Equatable {
        var leading: Bool
        var trailing: Bool
    }

    /// The scroll view's coordinate space, which the instruments are measured in.
    static let space = "scope-overflow"

    /// Width of the fade at an edge that hides something.
    static let fadeWidth: CGFloat = 26

    /// Which edges have content beyond them. `content` is the instruments'
    /// frame in the scroll view's own coordinates, so its `minX` goes
    /// negative as they are scrolled. A point of slack: a strip that fits to
    /// within rounding is not hiding anything.
    static func hidden(content: CGRect, viewport: CGFloat) -> Hidden {
        // Not measured yet: nothing is known to be hidden.
        guard viewport > 0, content.width > 0 else { return Hidden(leading: false, trailing: false) }
        return Hidden(leading: content.minX < -1, trailing: content.maxX > viewport + 1)
    }

    struct Fade: View {
        let hidden: Hidden

        var body: some View {
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(hidden.leading ? 0 : 1), .black],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: fadeWidth)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(hidden.trailing ? 0 : 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: fadeWidth)
            }
        }
    }
}

// MARK: - Palette

enum ScopePalette {
    /// Black. A lit cell is opaque and as dark as its count is low, so on the
    /// near-black this used to be (#0B0C0E) the faintest points — the ones
    /// near 0 — were darker than the panel around them and read as holes.
    /// On black, every lit point is at least as bright as what surrounds it.
    static let background = Color.black
    /// The instruments' 1 pt outline, and the controls plate's.
    static let panelBorder = Color.white.opacity(0.10)
    /// Behind the strip's buttons: dark enough to hide a title scrolled
    /// under it, on the same black as the instruments.
    static let controlPlate = Color.black.opacity(0.85)
    static let red = Color(red: 1.0, green: 0.23, blue: 0.19)
    static let green = Color(red: 0.19, green: 0.88, blue: 0.38)
    static let blue = Color(red: 0.24, green: 0.48, blue: 1.0)
}

public extension VideoScopesView where Trailing == EmptyView {
    init(monitor: ScopeMonitor) {
        self.init(monitor: monitor) { EmptyView() }
    }
}

// MARK: - Chrome

private struct ScopePanel<Accessory: View, Content: View>: View {
    let title: String
    /// Room left at the end of the title row for the strip's own controls.
    var titleInset: CGFloat = 0
    var titleYieldsToAccessory = false
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    private func titleRow(showingTitle: Bool) -> some View {
        HStack(spacing: 8) {
            if showingTitle {
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 4)
            accessory
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ScopeControls.gapToInstrument) {
            ViewThatFits(in: .horizontal) {
                titleRow(showingTitle: true)
                // Too narrow for both: the readout stays — it names its own
                // channels — and the title, which would wrap onto a second
                // line and push this panel below its neighbours, goes.
                if titleYieldsToAccessory { titleRow(showingTitle: false) }
            }
            .padding(.trailing, titleInset)
            // As tall as the controls plate on every panel, so the plate sits
            // inside the row instead of over the instrument, and the
            // instruments all start at the same height.
            .frame(minHeight: ScopeControls.plateHeight)
            content
                .background(ScopePalette.background)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(ScopePalette.panelBorder, lineWidth: 1))
        }
    }
}

// MARK: - Waveform

struct WaveformDisplay: View {
    let image: CGImage?
    let mode: ScopeWaveform.Mode
    var scale: ScopeMonitor.Configuration.WaveformScale = .percent
    var graticule: Double = 0.6

    /// Room for the numbers, beside the trace rather than over it.
    private let gutter: CGFloat = 30
    private let inset: CGFloat = 6

    var body: some View {
        ZStack(alignment: .topLeading) {
            GeometryReader { proxy in
                let plot = plotRect(in: proxy.size)
                if let image {
                    Image(decorative: image, scale: 1, orientation: .up)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: plot.width, height: plot.height)
                        .offset(x: plot.minX, y: plot.minY)
                }
            }
            Canvas { context, size in
                let plot = plotRect(in: size)
                // Every ten percent; the floor, the ceiling and the middle are
                // the three a colourist reads first.
                for step in 0...10 {
                    let fraction = Double(step) / 10
                    let y = plot.maxY - plot.height * fraction
                    let weight: Double = (step == 0 || step == 10) ? 0.75 : (step == 5 ? 0.46 : 0.22)
                    var path = Path()
                    path.move(to: CGPoint(x: plot.minX, y: y))
                    path.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(path, with: .color(.white.opacity(weight * graticule)), lineWidth: 0.5)

                    guard step % 2 == 0 || scale == .percent && step % 5 == 0 else { continue }
                    guard step % 2 == 0 else { continue }
                    let text: String
                    switch scale {
                    case .percent: text = "\(step * 10)"
                    case .codeValue12: text = "\(Int((fraction * 4095).rounded()))"
                    }
                    context.draw(Text(verbatim: text)
                                    .font(.system(size: 9).monospacedDigit())
                                    .foregroundStyle(.white.opacity(min(1, 0.35 + graticule * 0.5))),
                                 at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
                }
                // The panel dividers and their names, so a parade reads as
                // three instruments rather than one very wide one.
                if mode == .parade {
                    for panel in 1..<3 {
                        let x = plot.minX + plot.width * Double(panel) / 3
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: plot.minY))
                        path.addLine(to: CGPoint(x: x, y: plot.maxY))
                        context.stroke(path, with: .color(.white.opacity(0.4 * graticule)), lineWidth: 0.5)
                    }
                    let names: [(String, Color)] = [("R", ScopePalette.red), ("G", ScopePalette.green),
                                                    ("B", ScopePalette.blue)]
                    for (index, name) in names.enumerated() {
                        let x = plot.minX + plot.width * (Double(index) + 0.5) / 3
                        context.draw(Text(verbatim: name.0)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(name.1.opacity(0.85)),
                                     at: CGPoint(x: x, y: plot.minY + 7))
                    }
                }
            }
        }
        .frame(minWidth: 180, minHeight: 120)
    }

    private func plotRect(in size: CGSize) -> CGRect {
        CGRect(x: gutter, y: inset,
               width: max(1, size.width - gutter - inset),
               height: max(1, size.height - inset * 2))
    }
}

// MARK: - Vectorscope

struct VectorscopeDisplay: View {
    let image: CGImage?
    var zoom: Double = 1
    var graticule: Double = 0.6

    var body: some View {
        Canvas { context, size in
            // The raster spans ±0.5 of chroma across its side, and red at
            // 100% sits about 0.63 of that from the centre — so the rings
            // are drawn in the same units the trace is plotted in, times
            // the zoom, rather than as fractions of the panel. Where each
            // mark goes is `VectorscopeGraticule`'s business; this draws.
            let layout = VectorscopeGraticule(size: size, zoom: zoom)
            let centre = layout.centre

            // Cross-hairs through the neutral axis.
            var cross = Path()
            cross.move(to: CGPoint(x: centre.x, y: 0))
            cross.addLine(to: CGPoint(x: centre.x, y: size.height))
            cross.move(to: CGPoint(x: 0, y: centre.y))
            cross.addLine(to: CGPoint(x: size.width, y: centre.y))
            context.stroke(cross, with: .color(.white.opacity(0.28 * graticule)), lineWidth: 0.5)

            // Saturation rings at a quarter, a half and three quarters of
            // the way to the red target: how far out the trace reaches.
            for ring in layout.rings {
                let r = ring.radius
                context.stroke(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r,
                                                      width: r * 2, height: r * 2)),
                               with: .color(.white.opacity((ring.fraction == 1 ? 0.3 : 0.16) * graticule)),
                               lineWidth: 0.5)
                if let label = ring.label {
                    context.draw(Text(verbatim: "\(Int(ring.fraction * 100))")
                                    .font(.system(size: 7).monospacedDigit())
                                    .foregroundStyle(.white.opacity(min(1, 0.3 + graticule * 0.4))),
                                 at: label)
                }
            }

            // The skin-tone line: where faces fall, whatever the complexion.
            var skinLine = Path()
            skinLine.move(to: centre)
            skinLine.addLine(to: layout.skinEnd)
            context.stroke(skinLine,
                           with: .color(Color(red: 1, green: 0.78, blue: 0.6).opacity(0.75 * graticule)),
                           style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

            // 75% boxes with their names, and 100% as crosses.
            for target in layout.targets {
                if let p = target.box {
                    let half = VectorscopeGraticule.boxHalf
                    context.stroke(Path(CGRect(x: p.x - half, y: p.y - half, width: half * 2, height: half * 2)),
                                   with: .color(.white.opacity(0.85 * graticule)), lineWidth: 0.75)
                }
                if let p = target.cross {
                    let arm = VectorscopeGraticule.crossHalf
                    var tick = Path()
                    tick.move(to: CGPoint(x: p.x - arm, y: p.y)); tick.addLine(to: CGPoint(x: p.x + arm, y: p.y))
                    tick.move(to: CGPoint(x: p.x, y: p.y - arm)); tick.addLine(to: CGPoint(x: p.x, y: p.y + arm))
                    context.stroke(tick, with: .color(.white.opacity(0.6 * graticule)), lineWidth: 0.75)
                }
                context.draw(Text(verbatim: target.name)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white.opacity(min(1, 0.4 + graticule * 0.5))),
                             at: target.label)
            }
        }
        // The trace is BEHIND the graticule and takes its size from it. As a
        // sibling it gave the panel its own ideal size — the raster's 384 —
        // so the panel was one width with a trace and another without.
        .background {
            if let image {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .interpolation(.high)
            }
        }
        .frame(minWidth: 120, minHeight: 120)
    }
}

// MARK: - Histogram

struct HistogramDisplay: View {
    let channels: [[Float]]
    var graticule: Double = 0.6

    var body: some View {
        Canvas { context, size in
            // Quarter marks, so "where is the middle" has an answer.
            for step in 0...4 {
                let x = size.width * Double(step) / 4
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(.white.opacity((step == 0 || step == 4 ? 0.4 : 0.2) * graticule)),
                               lineWidth: 0.5)
            }
            guard channels.count == 3 else { return }
            let tints: [Color] = [ScopePalette.red, ScopePalette.green, ScopePalette.blue]
            // Added, not stacked with transparency: where the three overlap
            // the fill goes towards white, the same reading as the overlay.
            context.blendMode = .plusLighter
            for (index, bins) in channels.enumerated() {
                guard bins.count > 1 else { continue }
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (bin, value) in bins.enumerated() {
                    let x = size.width * Double(bin) / Double(bins.count - 1)
                    path.addLine(to: CGPoint(x: x, y: size.height * (1 - Double(min(1, value)))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                context.fill(path, with: .color(tints[index].opacity(0.55)))
                context.stroke(path, with: .color(tints[index].opacity(0.9)), lineWidth: 0.5)
            }
        }
        .frame(minWidth: 100, minHeight: 120)
    }
}
