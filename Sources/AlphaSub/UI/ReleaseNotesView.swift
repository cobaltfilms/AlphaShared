import SwiftUI
import AppKit
import AlphaSubCore

// MARK: - All-versions Release Notes (issue #26)
//
// Shows the notes for EVERY published version (newest first), fetched from the
// feed's public GitHub releases API, so a user who skipped several updates can review all the
// changes since their build. Reachable from Help ▸ Release Notes… and from a
// button in the update window.

struct ReleaseNotesView: View {
    @ObservedObject var updater: UpdateManager
    /// Dismisses the sheet this view is hosted in. Supplied by the controller.
    var onClose: () -> Void = {}

    @State private var notes: [ReleaseNote] = []
    @State private var isLoading = true

    /// The running app's marketing version, so we can mark "you're on this one".
    private var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 480)
        .task { await load() }
    }

    private var header: some View {
        HStack {
            Text("Release Notes")
                .font(.title2).bold()
            Spacer()
            Button {
                Task { await load() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload")
            .disabled(isLoading)
        }
        .padding(16)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Done") { onClose() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        if isLoading {
            VStack(spacing: 10) {
                ProgressView()
                Text("Loading release notes…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if notes.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.secondary)
                Text("Couldn't load release notes.").foregroundStyle(.secondary)
                Text("Check your connection and try Reload.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(notes) { note in
                        releaseBlock(note)
                        if note.id != notes.last?.id { Divider() }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func releaseBlock(_ note: ReleaseNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(note.title).font(.headline)
                if note.prerelease {
                    Text("BETA").font(.caption2).bold()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.orange.opacity(0.2)).clipShape(Capsule())
                }
                if isCurrent(note) {
                    Text("YOU'RE HERE").font(.caption2).bold()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.2)).clipShape(Capsule())
                }
                Spacer()
                if !note.date.isEmpty {
                    Text(note.date).font(.caption).foregroundStyle(.secondary)
                }
            }
            MarkdownNotes(text: strippedBody(note.body))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Drop a leading version header (e.g. "## AlphaSUB 1.4.2") from the notes
    /// body — it duplicates the per-entry title header shown above (#46).
    /// Matches both the current "AlphaSUB" casing and historical "AlphaSub"
    /// headers from older appcast entries.
    /// Section headers like "## New" / "## Fixes" are untouched.
    private func strippedBody(_ body: String) -> String {
        var lines = body.components(separatedBy: "\n")
        while let first = lines.first {
            let t = first.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { lines.removeFirst(); continue }
            if t.range(of: #"^#{1,3}\s*AlphaS[Uu][Bb]\b"#, options: .regularExpression) != nil {
                lines.removeFirst()
                while let n = lines.first, n.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.removeFirst()
                }
            }
            break
        }
        return lines.joined(separator: "\n")
    }

    /// True when this release is the running version (tag "v1.4.0" or
    /// "alphadcp-v1.4.0" ~ version "1.4.0").
    private func isCurrent(_ note: ReleaseNote) -> Bool {
        !currentVersion.isEmpty && note.version == currentVersion
    }

    private func load() async {
        isLoading = true
        notes = await updater.fetchAllReleaseNotes()
        isLoading = false
    }
}

// MARK: - Markdown rendering (issue #47)

/// Renders the subset of markdown release notes actually use — headings, bullet
/// and numbered lists, code spans, rules, and inline emphasis/links — as real
/// SwiftUI text. `AttributedString(markdown:)` alone only handles the inline
/// layer, which left every "##" and "-" on screen as literal punctuation.
struct MarkdownNotes: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    Text(inline(content))
                        .font(.system(size: level <= 1 ? 15 : (level == 2 ? 13.5 : 12.5),
                                      weight: .semibold))
                        .padding(.top, 6)
                case .bullet(let indent, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(indent > 0 ? "◦" : "•")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        Text(inline(content)).font(.system(size: 12))
                    }
                    .padding(.leading, CGFloat(indent) * 14)
                case .numbered(let marker, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker)
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(inline(content)).font(.system(size: 12))
                    }
                case .paragraph(let content):
                    Text(inline(content)).font(.system(size: 12))
                case .rule:
                    Divider().padding(.vertical, 4)
                case .blank:
                    Spacer().frame(height: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Second lock on the same door: whatever reaches a `Text` here as a
        // link, only an https one is opened (`ReleaseNotesText`).
        .environment(\.openURL, OpenURLAction { url in
            ReleaseNotesText.allowsLink(url) ? .systemAction : .discarded
        })
    }

    private enum Block {
        case heading(level: Int, String)
        case bullet(indent: Int, String)
        case numbered(marker: String, String)
        case paragraph(String)
        case rule
        case blank
    }

    private var blocks: [Block] {
        var out: [Block] = []
        for rawLine in text.components(separatedBy: "\n") {
            let leading = rawLine.prefix { $0 == " " || $0 == "\t" }.count
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                // Collapse runs of blank lines into a single gap.
                if case .blank = out.last { continue }
                out.append(.blank)
            } else if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" }), line.count >= 3 {
                out.append(.rule)
            } else if line.hasPrefix("#") {
                let hashes = line.prefix { $0 == "#" }.count
                out.append(.heading(level: hashes,
                                    String(line.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
                out.append(.bullet(indent: leading >= 2 ? 1 : 0, String(line.dropFirst(2))))
            } else if let dot = line.firstIndex(of: "."),
                      line[line.startIndex..<dot].allSatisfy(\.isNumber),
                      line.index(after: dot) < line.endIndex,
                      line[line.index(after: dot)] == " " {
                out.append(.numbered(marker: String(line[...dot]),
                                     String(line[line.index(dot, offsetBy: 2)...])))
            } else {
                out.append(.paragraph(line))
            }
        }
        return out
    }

    /// Emphasis, code spans and links inside one block. The notes are feed
    /// data, so only https links stay live — see `ReleaseNotesText`.
    private func inline(_ s: String) -> AttributedString {
        ReleaseNotesText.inline(s)
    }
}

// MARK: - Presentation

/// Presents the release notes as a sheet on the main window, so it behaves like
/// every other AlphaSub dialog (issue #47): it stays with its document window
/// and goes away with it, rather than outliving the app's main window as a
/// free-floating panel.
@MainActor
public final class ReleaseNotesWindowController {
    public static let shared = ReleaseNotesWindowController()
    private var sheet: NSWindow?
    private weak var host: NSWindow?

    public func show(updater: UpdateManager) {
        // Already on screen — a second menu invocation shouldn't stack sheets.
        if sheet != nil { return }
        guard let host = Self.hostWindow() else { return }
        self.host = host

        let hosting = NSHostingController(rootView: ReleaseNotesView(
            updater: updater,
            onClose: { [weak self] in self?.close() }))
        let sheet = NSWindow(contentViewController: hosting)
        sheet.setContentSize(NSSize(width: 620, height: 560))
        sheet.styleMask = [.titled, .resizable, .fullSizeContentView]
        self.sheet = sheet
        host.beginSheet(sheet) { [weak self] _ in self?.sheet = nil }
    }

    func close() {
        guard let sheet else { return }
        host?.endSheet(sheet)
        sheet.orderOut(nil)
        self.sheet = nil
    }

    /// The document window to attach to. A sheet can't be attached to another
    /// sheet, so anything already acting as one is skipped.
    private static func hostWindow() -> NSWindow? {
        if let main = NSApp.mainWindow, main.sheetParent == nil { return main }
        if let key = NSApp.keyWindow, key.sheetParent == nil { return key }
        return NSApp.windows.first { $0.isVisible && $0.sheetParent == nil && $0.canBecomeMain }
    }
}
