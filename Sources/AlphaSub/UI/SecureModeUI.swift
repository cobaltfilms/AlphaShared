import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AlphaSubCore

// MARK: - Observable mirror of SecureMode

/// SwiftUI-observable mirror of the static ``SecureMode`` switch so the menu
/// checkmark, window badge, and sheets update live when the mode changes.
/// (Deliberately not @MainActor so `shared` can seed view property wrappers;
/// the published value is only ever mutated on the main queue.)
public final class SecureModeModel: ObservableObject {
    public static let shared = SecureModeModel()

    @Published public private(set) var isEnabled: Bool = SecureMode.isEnabled

    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: SecureMode.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.isEnabled = SecureMode.isEnabled
        }
    }
}

// MARK: - Controller (confirmation dialogs + audit-log export)

@MainActor
public enum SecureModeController {

    /// Toggle Secure Mode after an explicit confirmation, mirroring the
    /// NSAlert style used elsewhere (ffmpeg install, media relink).
    public static func toggleWithConfirmation() {
        let alert = NSAlert()
        if SecureMode.isEnabled {
            alert.messageText = String(localized: "Turn Off Secure Mode?")
            alert.informativeText = String(localized: "Leaving Secure Mode re-enables network features (update checks, bug reports, AI model downloads). The audit log records that Secure Mode was turned off.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "Turn Off Secure Mode"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn {
                SecureMode.setEnabled(false)
            }
        } else {
            alert.messageText = String(localized: "Turn On Secure Mode?")
            alert.informativeText = String(localized: "Entering Secure Mode blocks all network features — update checks, bug reports and feedback, and AI model or tool downloads — and keeps a tamper-evident audit log of project, media, import, and export activity. Secure Mode persists across launches until you turn it off.")
            alert.alertStyle = .informational
            alert.addButton(withTitle: String(localized: "Turn On Secure Mode"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            if alert.runModal() == .alertFirstButtonReturn {
                SecureMode.setEnabled(true)
            }
        }
    }

    /// Concatenate every audit-log session file into one export, verifying
    /// each hash chain, and save it via an NSSavePanel. The export's first
    /// line is a header stating the verification result.
    public static func exportAuditLog() {
        let export = AuditLog.shared.exportText()
        guard export.fileCount > 0 else {
            let alert = NSAlert()
            alert.messageText = String(localized: "No audit log yet")
            alert.informativeText = String(localized: "The audit log is written while Secure Mode is on. Turn on Secure Mode and work with a project to record entries.")
            alert.alertStyle = .informational
            alert.runModal()
            return
        }

        let panel = NSSavePanel()
        var types: [UTType] = []
        if let jsonl = UTType(filenameExtension: "jsonl") { types.append(jsonl) }
        types.append(.plainText)
        panel.allowedContentTypes = types
        panel.canCreateDirectories = true
        let stamp = ISO8601DateFormatter.string(
            from: Date(), timeZone: .current,
            formatOptions: [.withFullDate])
        panel.nameFieldStringValue = "AlphaSub-AuditLog-\(stamp).jsonl"
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return }

        do {
            try export.text.write(to: url, atomically: true, encoding: .utf8)
            let alert = NSAlert()
            alert.messageText = String(localized: "Audit log exported")
            alert.informativeText = export.allVerified
                ? String(localized: "Hash-chain verification: PASSED (\(export.fileCount) session file(s)).")
                : String(localized: "Hash-chain verification: FAILED — one or more session files have been modified since they were written.")
            alert.alertStyle = export.allVerified ? .informational : .warning
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn't export the audit log")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}

// MARK: - Window badge

/// Persistent lock/shield indicator shown in the main window's toolbar while
/// Secure Mode is on.
public struct SecureModeBadge: View {
    public init() {}

    public var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.shield.fill")
            Text("Secure Mode")
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(.green)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.green.opacity(0.14), in: Capsule())
        .overlay(Capsule().stroke(Color.green.opacity(0.35), lineWidth: 1))
        .help(Text("Secure Mode is on: all network access is blocked and a hash-chained audit log is kept. Toggle it from the AlphaSUB menu."))
        .accessibilityIdentifier("secureModeBadge")
    }
}
