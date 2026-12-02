import SwiftUI

// MARK: - Viewer settings, under the picture
//
// These belong on the player, not in Preferences: they are judged by looking at
// the picture — is that bar in the film or in my player, does the second line
// clear the framing — and a setting you have to leave the picture to change is
// one you change once and then stop using.
//
// One view for both apps over one set of UserDefaults keys, so two copies
// cannot drift into two ways of setting the same value.

/// The gear beside the transport: opens the viewer settings over the picture.
public struct ViewerSettingsButton: View {
    @ObservedObject private var settings: ViewerGuideSettings
    @State private var showing = false
    /// The colour of the gear while a setting is on; nil is the system
    /// accent, as before. AlphaDCP's console look passes its own accent.
    private let activeColor: Color?

    public init(settings: ViewerGuideSettings = .shared, activeColor: Color? = nil) {
        self.settings = settings
        self.activeColor = activeColor
    }

    /// Whether anything is currently drawn over the picture — the button says
    /// so, because a guide left on is otherwise only visible on the picture it
    /// is drawn over, which is exactly where it will be mistaken for the film.
    private var isActive: Bool {
        settings.showsSubtitleSafeArea || settings.ratioGuide != nil
            || settings.background != .black
    }

    public var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName: isActive ? "gearshape.fill" : "gearshape")
                .foregroundStyle(isActive ? (activeColor ?? Color.accentColor) : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(String(localized: "Viewer settings — background, subtitle line guides and framing guide. They are drawn over the picture here only and never reach a package."))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ViewerGuidesSettingsView(settings: settings)
                .padding(14)
                .frame(width: 340)
        }
    }
}

/// The settings themselves, as a plain form so the popover and any other host
/// show the same thing.
public struct ViewerGuidesSettingsView: View {
    @ObservedObject private var settings: ViewerGuideSettings

    public init(settings: ViewerGuideSettings = .shared) {
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Viewer")
                .font(.headline)
            LabeledContent {
                Picker("", selection: $settings.background) {
                    ForEach(ViewerBackground.allCases) { shade in
                        Text(shade.label).tag(shade)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)
            } label: {
                FieldLabel(String(localized: "Background around the picture"),
                           help: String(localized: "What the player paints where the picture does not reach — the letterbox. Grey is the useful one for a film with blanking baked into the image: against black, the film's own bars and the player's letterbox are the same colour and cannot be told apart. Nothing outside the player changes."))
            }

            Toggle(isOn: $settings.showsSubtitleSafeArea) {
                FieldLabel(String(localized: "Show subtitle line guides"),
                           help: String(localized: "Draws where the two subtitle lines land: the first at its Vposition — percent up from the bottom, as the subtitle XML states it — and the second one line-height above. Measured against the framing guide when one is set, otherwise against the picture."))
            }
            if settings.showsSubtitleSafeArea {
                percentRow(title: String(localized: "First line"),
                           help: String(localized: "Where the bottom line of a cue sits, as a percentage of the picture height measured UP from the bottom edge. The same number a subtitle document carries as Vposition against Valign=\"bottom\"."),
                           value: $settings.firstLinePercent)
                percentRow(title: String(localized: "Line height"),
                           help: String(localized: "How far above the first line the second one sits, as a percentage of the picture height. Together the two guides show where a two-line cue lands."),
                           value: $settings.lineHeightPercent)
                fileLayoutRow
            }

            LabeledContent {
                Picker("", selection: Binding(
                    get: { settings.ratioGuideLabel ?? "" },
                    set: { settings.ratioGuideLabel = $0.isEmpty ? nil : $0 })) {
                    Text("None").tag("")
                    ForEach(ViewerRatioGuide.presets) { guide in
                        Text(guide.label).tag(guide.label)
                    }
                    Divider()
                    Text("Custom…").tag(ViewerRatioGuide.customLabel)
                }
                .labelsHidden()
                .frame(maxWidth: 160)
            } label: {
                FieldLabel(String(localized: "Framing guide"),
                           help: String(localized: "Outlines the largest rectangle of this ratio inside the picture — the framing the film is meant to be seen in, which is not always the ratio of its container. 1.66 is here because it is a common European delivery and DaVinci Resolve's guides have no entry for it."))
            }
            if settings.usesCustomRatio {
                LabeledContent {
                    HStack(spacing: 6) {
                        // A stepper as well as the field: a delivery spec gives
                        // you a number to type, but comparing 2.35 against 2.39
                        // by eye is done by nudging it.
                        TextField("", value: $settings.customRatio,
                                  format: .number.precision(.fractionLength(0...3)))
                            .labelsHidden()
                            .frame(width: 70)
                            .multilineTextAlignment(.trailing)
                        Stepper("", value: $settings.customRatio, in: 1...4, step: 0.01)
                            .labelsHidden()
                    }
                } label: {
                    FieldLabel(String(localized: "Custom ratio"),
                               help: String(localized: "Width divided by height, between 1.00 and 4.00 — 2.10 for a Univisium delivery, 1.43 for IMAX. The guide outlines the largest rectangle of this shape that fits inside the picture."))
                }
            }
            if settings.ratioGuide != nil {
                Toggle(isOn: $settings.showsRatioGuide) {
                    FieldLabel(String(localized: "Show the framing guide"),
                               help: ViewerGuideSettings.framingPlacesSubtitles
                                ? String(localized: "Off hides the outline and the mask but keeps the guide: subtitles are still placed inside the framing.")
                                : String(localized: "Off hides the outline and the mask but keeps the guide set."))
                }
                Toggle(isOn: $settings.ratioGuideDims) {
                    FieldLabel(String(localized: "Mask outside the framing guide"),
                               help: String(localized: "Covers what falls outside the guide, the way a projector's masking would — so the framing is judged as it will be seen. Off leaves the whole picture visible with the guide outlined over it."))
                }
            }
            Divider()
            Text(ViewerGuideSettings.framingPlacesSubtitles
                 ? String(localized: "Subtitles are placed inside the framing guide — here, on SDI and in burn-in exports — and the guide is remembered for each video. Nothing here changes a subtitle file.")
                 : String(localized: "Drawn over the picture in this viewer only. Guides never reach an export, an SDI output or a subtitle's position — nothing here changes a package."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What the loaded file actually declares, and one click to match it.
    ///
    /// Without this the two numbers above are a guess, and a wrong guess reads
    /// as a rendering fault: a DCP that puts its lines 7 % apart, judged
    /// against a guide left at 6 %, looks like the upper line is misplaced
    /// when it is exactly where the file asks. Shown only when the file says
    /// something the guides are not already set to — a guide that agrees needs
    /// no comment.
    @ViewBuilder
    private var fileLayoutRow: some View {
        if settings.measuredDiffersFromGuides, let m = settings.measured {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("This file")
                        .font(.caption.weight(.medium))
                    Text(verbatim: fileLayoutSummary(m))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(String(localized: "Match the File")) {
                    settings.adoptMeasured()
                }
                .controlSize(.small)
                .help(String(localized: "Set the two guides above to the positions this file actually uses, so the guides and the picture agree."))
            }
            .padding(.top, 2)
        }
    }

    private func fileLayoutSummary(_ m: ViewerGuideSettings.MeasuredLayout) -> String {
        var parts: [String] = []
        if let f = m.firstLinePercent {
            parts.append(String(localized: "first line \(String(format: "%.1f", f)) %"))
        }
        if let l = m.lineHeightPercent {
            parts.append(String(localized: "line height \(String(format: "%.1f", l)) %"))
        }
        return parts.joined(separator: ", ")
    }

    private func percentRow(title: String, help: String,
                            value: Binding<Double>) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                // A plain track: `step:` made AppKit draw a tick for every
                // half percent, 61 of them, a striped bar nobody can read.
                // The half-percent steps are kept by rounding the value.
                Slider(value: Binding(get: { value.wrappedValue },
                                      set: { value.wrappedValue = ($0 * 2).rounded() / 2 }),
                       in: 0...30)
                    .frame(maxWidth: 200)
                Text(String(format: "%.1f %%", value.wrappedValue))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 60, alignment: .trailing)
            }
        } label: {
            FieldLabel(title, help: help)
        }
    }
}
