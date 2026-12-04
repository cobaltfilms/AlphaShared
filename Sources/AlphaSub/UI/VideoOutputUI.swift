import SwiftUI
import AppKit

// Shared video-output UI for both applications.
//
// AlphaSUB and AlphaDCP drive the same card through the same bridge, so the
// operator-facing parts of that — the warnings, the stats panel — are written
// once here rather than twice in two app targets that would drift apart. These
// views take plain values, not controller objects: the two controllers are
// separate types with the same job, and a view that insists on one of them
// cannot be shared.

/// States plainly that the output mode and the material disagree about frame
/// rate, and what that does.
///
/// Worth the space it takes: a card consuming frames faster (or slower) than
/// they are supplied drains or backs up its queue steadily, and the symptom —
/// picture drifting behind sound — reads as buffering, latency, or a slow
/// decoder. It cost a day on 2026-08-11 before anyone compared the two numbers,
/// which is why this names both rather than saying "mismatch".
public struct DeckLinkRateMismatchNotice: View {
    private let sourceFPS: Double
    private let outputFPS: Double
    private let noExactModeAvailable: Bool

    public init(sourceFPS: Double, outputFPS: Double, noExactModeAvailable: Bool) {
        self.sourceFPS = sourceFPS
        self.outputFPS = outputFPS
        self.noExactModeAvailable = noExactModeAvailable
    }

    private static func rate(_ fps: Double) -> String {
        fps.rounded() == fps ? String(format: "%.0f", fps) : String(format: "%.2f", fps)
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("The output mode runs at \(Self.rate(outputFPS)) fps; the material is \(Self.rate(sourceFPS)) fps.")
                    .fontWeight(.medium)
                Text(noExactModeAvailable
                     ? String(localized: "This device offers no mode at \(Self.rate(sourceFPS)) fps. The picture will drift against the sound for as long as it plays — use a device or connection that supports the rate.")
                     : String(localized: "The picture will drift against the sound for as long as it plays. Choose a mode at \(Self.rate(sourceFPS)) fps."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Audio offset against the SDI picture

/// The SDI audio offset, to the millisecond: its bounds, the round values the
/// menu lists, what an operator may type, and the window that asks.
///
/// Embedding, the offset moves the card's own stream either way. Not
/// embedding, it holds this Mac's output back to meet the late SDI picture,
/// and sound already decoded cannot be made to arrive earlier, so only
/// positive values exist. One second either way is the shared engine's
/// limit, not a taste: `DeckLinkAudioTrim` and `AudioDelayLine` are both sized
/// for it, so a larger value would be clamped downstream while the menu went
/// on showing it.
public enum DeckLinkAudioOffset {
    public static let maximumMilliseconds = 1000

    public static func range(embedded: Bool) -> ClosedRange<Int> {
        embedded ? -maximumMilliseconds...maximumMilliseconds : 0...maximumMilliseconds
    }

    public static func clamped(_ milliseconds: Int, embedded: Bool) -> Int {
        let r = range(embedded: embedded)
        return min(max(milliseconds, r.lowerBound), r.upperBound)
    }

    /// The round values the menu lists. A room is measured, not guessed, so
    /// any other value is typed (`prompt`).
    public static func choices(embedded: Bool) -> [Int] {
        embedded
            ? [-200, -100, -50, -20, -10, 0, 10, 20, 50, 100, 200]
            : [0, 10, 20, 40, 60, 80, 100, 150, 200, 300, 400, 500]
    }

    /// Reads "37", "+37", "-20", "37 ms", "−20ms" (typographic minus included).
    /// Nil for anything else, rather than a guess the operator did not type.
    public static func parse(_ text: String) -> Int? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2212}", with: "-")
        if s.lowercased().hasSuffix("ms") {
            s = String(s.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        // Digits after at most one sign: removing a "+" and handing the rest to
        // `Int` would take "+-3".
        let negative = s.hasPrefix("-")
        let digits = (negative || s.hasPrefix("+")) ? s.dropFirst() : Substring(s)
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let magnitude = Int(digits) else { return nil }
        return negative ? -magnitude : magnitude
    }

    /// Asks for a value and returns it clamped, or nil if the operator
    /// cancelled or typed something that is not a whole number of milliseconds.
    @MainActor
    public static func prompt(current: Int, embedded: Bool) -> Int? {
        // Plain digits: an Int interpolated here is formatted for the locale,
        // and a Belgian Mac then reads "from -1.000 to 1.000" — one millisecond.
        let lowestText = String(range(embedded: embedded).lowerBound)
        let highestText = String(range(embedded: embedded).upperBound)
        let alert = NSAlert()
        alert.messageText = String(localized: "Audio Offset")
        alert.informativeText = embedded
            ? String(localized: "Milliseconds, from \(lowestText) to \(highestText). Positive delays the sound the card is sending, negative brings it forward.")
            : String(localized: "Milliseconds, from \(lowestText) to \(highestText). Holds this Mac's own sound back to meet the SDI picture.")
        let field = NSTextField(string: String(current))
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        field.alignment = .right
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn,
              let value = parse(field.stringValue) else { return nil }
        return clamped(value, embedded: embedded)
    }
}

/// The Video Output menu's Audio Offset submenu: the round values, then
/// Custom… for any other, to the millisecond. A value off the list shows as
/// "Custom: 37 ms…", checked.
///
/// Built only from menu primitives (Menu, Button, Divider), which is what a
/// `CommandMenu` renders.
public struct DeckLinkAudioOffsetMenu: View {
    @Binding private var milliseconds: Int
    private let embedded: Bool

    public init(milliseconds: Binding<Int>, embedded: Bool) {
        self._milliseconds = milliseconds
        self.embedded = embedded
    }

    public var body: some View {
        Menu("Audio Offset") {
            ForEach(DeckLinkAudioOffset.choices(embedded: embedded), id: \.self) { ms in
                Button {
                    milliseconds = ms
                } label: {
                    if milliseconds == ms {
                        Label("\(ms) ms", systemImage: "checkmark")
                    } else {
                        Text("\(ms) ms")
                    }
                }
            }
            Divider()
            Button {
                // Deferred: a modal alert raised from inside a menu action
                // re-enters the menu's own tracking.
                let current = milliseconds, embedded = embedded, binding = $milliseconds
                DispatchQueue.main.async {
                    if let ms = DeckLinkAudioOffset.prompt(current: current, embedded: embedded) {
                        binding.wrappedValue = ms
                    }
                }
            } label: {
                if DeckLinkAudioOffset.choices(embedded: embedded).contains(milliseconds) {
                    Text("Custom…")
                } else {
                    Label("Custom: \(milliseconds) ms…", systemImage: "checkmark")
                }
            }
        }
    }
}

// MARK: - Fit or fill the SDI raster

/// Fill the SDI raster instead of fitting the whole picture
/// (`DeckLinkOutputting.setFillsFrame`). A Flat (1998×1080) on a 1080p output
/// is then its middle 1920 columns copied 1:1, with no black bars and no
/// scaling, instead of 1920×1038 between two 21 px bars.
public struct DeckLinkFillFrameToggle: View {
    @Binding private var isOn: Bool

    public init(isOn: Binding<Bool>) {
        self._isOn = isOn
    }

    public var body: some View {
        Toggle("Fill Frame (no black bars)", isOn: $isOn)
            .help(String(localized: "Cover the whole output picture and crop what overhangs, instead of showing the whole picture with black bars. A Flat (1.85) on a 1080p output loses 39 pixels on each side."))
    }
}
