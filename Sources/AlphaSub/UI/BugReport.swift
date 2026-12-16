import SwiftUI
import AppKit
import AlphaSubCore

/// Which app the report came from.
///
/// Read from the bundle, never compiled in: this file is shared by AlphaSUB and
/// AlphaDCP, and a hard-coded name meant an AlphaDCP tester filed an AlphaSUB
/// bug — with AlphaSUB's version in the diagnostics.
enum ReportingApp {
    static var displayName: String {
        (Bundle.main.infoDictionary?["CFBundleName"] as? String).map {
            $0 == "AlphaSub" ? "AlphaSUB" : $0
        } ?? "AlphaSUB"
    }

    /// The name the feedback service files a report under. Resolved from the
    /// running bundle for the same reason `displayName` is; anything
    /// unrecognised — `swift test`, a command-line tool — reports as AlphaSUB.
    static var productID: String {
        Bundle.main.bundleIdentifier == "be.cobaltfilms.alphadcp" ? "alphadcp" : "alphasub"
    }

    /// The public repository whose tracker takes this app's reports. AlphaDCP
    /// has its own: its reports used to land in AlphaSUB's tracker, where
    /// they outnumbered AlphaSUB's. Anything unrecognised reports to AlphaSUB.
    static var issueRepository: String {
        issueRepository(forBundleIdentifier: Bundle.main.bundleIdentifier)
    }

    static func issueRepository(forBundleIdentifier identifier: String?) -> String {
        identifier == "be.cobaltfilms.alphadcp" ? "cobaltfilms/AlphaDCP" : "cobaltfilms/AlphaSub"
    }
}

/// Collects a short report plus automatic diagnostics and lets the user send
/// it by email, copy it, or open a public issue on GitHub.
enum BugReport {

    static let contactEmail = "issues@alpha-sub.com"
    /// Every feature is free, so each app has one tracker and it is the
    /// public one, in the app's own repository.
    static var newIssueURL: String { newIssueURL(repository: ReportingApp.issueRepository) }

    static func newIssueURL(repository: String) -> String {
        "https://github.com/\(repository)/issues/new"
    }

    /// Open the new-issue page on GitHub, pre-filled with the report.
    static func openIssue(title: String, body: String) {
        guard !SecureMode.isEnabled else { return }
        var comps = URLComponents(string: newIssueURL)
        comps?.queryItems = [
            URLQueryItem(name: "title", value: title.isEmpty ? "Bug report" : title),
            URLQueryItem(name: "body", value: body),
        ]
        if let url = comps?.url { NSWorkspace.shared.open(url) }
    }

    /// App + system facts appended to every report.
    static func diagnostics() -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build   = info?["CFBundleVersion"] as? String ?? "?"
        let os      = ProcessInfo.processInfo.operatingSystemVersionString
        let arch: String
        #if arch(arm64)
        arch = "Apple Silicon (arm64)"
        #else
        arch = "Intel (x86_64)"
        #endif
        return """
        — Diagnostics —
        \(ReportingApp.displayName): \(version) (\(build))
        macOS: \(os)
        Architecture: \(arch)
        """
    }

    static func fullReport(summary: String, details: String) -> String {
        """
        \(details)

        \(diagnostics())
        """
    }

    static func sendEmail(summary: String, details: String) {
        guard !SecureMode.isEnabled else { return }
        let subject = "\(ReportingApp.displayName) bug: \(summary.isEmpty ? "(no summary)" : summary)"
        let body = fullReport(summary: summary, details: details)
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = contactEmail
        comps.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        if let url = comps.url { NSWorkspace.shared.open(url) }
    }

    static func copyToClipboard(summary: String, details: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(fullReport(summary: summary, details: details), forType: .string)
    }
}

// MARK: - Beta feedback (bugs + feature requests → email)

/// Collects beta-tester feedback — either a bug report or a feature request —
/// and sends it by email (or copies it) to the beta feedback address. Reuses
/// `BugReport.diagnostics()` so every message carries app + system facts.
/// Distinct from `BugReport`, which keeps the project-email bug path
/// untouched.
enum Feedback {

    static let contactEmail = "issues@alpha-sub.com"

    enum Kind: String, CaseIterable, Identifiable {
        case bug = "bug"
        case feature = "feature"
        var id: String { rawValue }
        var localizedName: String {
            switch self {
            case .bug:     return String(localized: "Bug")
            case .feature: return String(localized: "Feature Request")
            }
        }
        /// Prefix used in the email subject so triage can sort by type.
        var subjectTag: String {
            switch self {
            case .bug:     return "Bug"
            case .feature: return "Feature"
            }
        }
    }

    static func fullReport(summary: String, details: String) -> String {
        """
        \(details)

        \(BugReport.diagnostics())
        """
    }

    static func sendEmail(kind: Kind, summary: String, details: String) {
        guard !SecureMode.isEnabled else { return }
        let subject = "\(ReportingApp.displayName) feedback [\(kind.subjectTag)]: \(summary.isEmpty ? "(no summary)" : summary)"
        let body = fullReport(summary: summary, details: details)
        var comps = URLComponents()
        comps.scheme = "mailto"
        comps.path = contactEmail
        comps.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: body)
        ]
        if let url = comps.url { NSWorkspace.shared.open(url) }
    }

    static func copyToClipboard(kind: Kind, summary: String, details: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(fullReport(summary: summary, details: details), forType: .string)
    }
}

// MARK: - Feedback submission client

/// Submits an in-app report to the feedback relay, which files it as a public
/// issue in the app's own GitHub repository (`Services/feedback-worker`).
/// Blocked in Secure Mode (network egress).
///
/// The relay is a Cloudflare Worker on its own name, under neither app's
/// website: the apps are open source and anyone may report, and the old
/// endpoint lived on the licence server, which went down and took every
/// report with it.
enum FeedbackClient {
    static let endpoint = URL(string: "https://feedback.cobaltfilms.be/api/feedback")!

    /// What the sheet says before anything is sent: the report is public.
    static var publicNotice: String {
        String(localized: "Reports are published as public issues on GitHub, without file paths or e-mail addresses. The issue opens in your browser once it is sent.")
    }

    /// The issue's address in the relay's answer, if it sent one back.
    static func issueURL(in data: Data?) -> URL? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["url"] as? String,
              let url = URL(string: text),
              url.scheme == "https", url.host == "github.com"
        else { return nil }
        return url
    }

    /// POST the report. `completion(true)` on HTTP 200; the issue it became
    /// is opened in the browser, so the reporter can follow it.
    ///
    /// A report carries no identity: there is no licence, so there is no
    /// e-mail to attach. Someone who wants an answer says so in the text.
    @MainActor
    static func submit(kind: String,
                       summary: String,
                       details: String,
                       completion: @escaping (Bool) -> Void) {
        guard !SecureMode.isEnabled else { completion(false); return }
        let payload: [String: Any] = [
            "kind": kind,
            "summary": summary,
            "details": details + "\n\n" + BugReport.diagnostics(),
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?",
            // Which app is reporting. Resolved from the running bundle — the
            // server used to tag every report "[AlphaSub]" because the client
            // never told it, so an AlphaDCP bug arrived filed against AlphaSUB
            // with AlphaDCP's version number in the diagnostics underneath.
            "product": ReportingApp.productID,
        ]
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            let issue = ok ? issueURL(in: data) : nil
            DispatchQueue.main.async {
                if let issue { NSWorkspace.shared.open(issue) }
                completion(ok)
            }
        }.resume()
    }
}

// MARK: - Send feedback sheet

public struct FeedbackSheet: View {
    public init() {}

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var secureMode = SecureModeModel.shared
    @State private var kind: Feedback.Kind = .bug
    @State private var summary = ""
    @State private var details = ""
    @State private var copied = false
    @State private var sending = false
    @State private var statusMsg: String?

    private var detailsPrompt: String {
        switch kind {
        case .bug:     return String(localized: "What happened? (steps to reproduce, what you expected)")
        case .feature: return String(localized: "What would you like AlphaSUB to do, and why?")
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send Feedback")
                .font(.headline)

            Picker("Type", selection: $kind) {
                ForEach(Feedback.Kind.allCases) { Text($0.localizedName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                Text("Summary").font(.caption).foregroundStyle(.secondary)
                TextField("", text: $summary,
                          prompt: Text(kind == .bug ? "Short description of the problem"
                                                    : "Short description of the idea"))
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(detailsPrompt).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $details)
                    .font(.system(size: 12))
                    .frame(height: 140)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
            }

            DisclosureGroup("Diagnostics attached automatically") {
                Text(BugReport.diagnostics())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)

            Text(FeedbackClient.publicNotice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if secureMode.isEnabled {
                Label(SecureMode.blockedMessage(feature: String(localized: "Sending feedback")),
                      systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Copy") {
                    Feedback.copyToClipboard(kind: kind, summary: summary, details: details)
                    copied = true
                }
                if copied { Text("Copied").font(.caption).foregroundStyle(.green) }
                Button("Also on GitHub") {
                    BugReport.openIssue(title: summary,
                                        body: Feedback.fullReport(summary: summary, details: details))
                }
                .disabled(secureMode.isEnabled)
                .help(Text("Open a public issue on the open-source GitHub repo"))
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(sending ? "Sending…" : "Send") {
                    sending = true; statusMsg = nil
                    FeedbackClient.submit(kind: kind.rawValue,
                                          summary: summary, details: details) { ok in
                        sending = false
                        if ok { dismiss() }
                        else { statusMsg = String(localized: "Couldn't send — copy it and email issues@alpha-sub.com, or try again.") }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((summary.isEmpty && details.isEmpty) || secureMode.isEnabled || sending)
            }
            if let statusMsg {
                Text(statusMsg).font(.caption).foregroundStyle(.orange)
            }

            HStack(spacing: 4) {
                Text("You can also chat with the community:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("Discord", destination: URL(string: "https://discord.gg/Ddy9BHW3s8")!)
                    .font(.caption)
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link("GitHub Discussions", destination: URL(string: "https://github.com/cobaltfilms/AlphaSub/discussions")!)
                    .font(.caption)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onChange(of: kind) { copied = false }
    }
}

// MARK: - Bug report sheet

public struct BugReportSheet: View {
    public init() {}

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var secureMode = SecureModeModel.shared
    @State private var summary = ""
    @State private var details = ""
    @State private var copied = false
    @State private var sending = false
    @State private var statusMsg: String?

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Report a Bug")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Summary").font(.caption).foregroundStyle(.secondary)
                TextField("Short description of the problem", text: $summary)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("What happened? (steps, what you expected)").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $details)
                    .font(.system(size: 12))
                    .frame(height: 140)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))
            }

            DisclosureGroup("Diagnostics attached automatically") {
                Text(BugReport.diagnostics())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption)

            Text(FeedbackClient.publicNotice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if secureMode.isEnabled {
                Label(SecureMode.blockedMessage(feature: String(localized: "Sending bug reports")),
                      systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Copy") {
                    BugReport.copyToClipboard(summary: summary, details: details)
                    copied = true
                }
                if copied { Text("Copied").font(.caption).foregroundStyle(.green) }
                Button("Also on GitHub") {
                    BugReport.openIssue(title: summary,
                                        body: BugReport.fullReport(summary: summary, details: details))
                }
                .disabled(secureMode.isEnabled)
                .help(Text("Open a public issue on the open-source GitHub repo"))
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(sending ? "Sending…" : "Send") {
                    sending = true; statusMsg = nil
                    FeedbackClient.submit(kind: "bug",
                                          summary: summary, details: details) { ok in
                        sending = false
                        if ok { dismiss() }
                        else { statusMsg = String(localized: "Couldn't send — copy it and email issues@alpha-sub.com, or try again.") }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled((summary.isEmpty && details.isEmpty) || secureMode.isEnabled || sending)
            }
            if let statusMsg {
                Text(statusMsg).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
