import SwiftUI
import AppKit
import AlphaSubCore

// MARK: - Appcast model

/// One entry in the remote appcast describing the latest available build.
public struct UpdateInfo: Decodable, Equatable {
    let version: String          // marketing version, e.g. "0.2"
    let build: String?           // optional build string, e.g. "0.2b2"
    let notes: String?           // human-readable release notes
    let url: String              // download URL of a zip containing AlphaSub.app
    let minimumSystemVersion: String?
}

/// One published release's notes, for the "all release notes" viewer (issue #26).
public struct ReleaseNote: Identifiable, Equatable {
    public let id: String        // tag, e.g. "v1.4.0" or "alphadcp-v1.6.1"
    let version: String   // the version the tag names, e.g. "1.6.1"
    let title: String     // release name
    let body: String      // markdown notes
    let date: String      // short published date
    let prerelease: Bool
}

// MARK: - Anonymous sessions and the redirect rule

/// Every request the updater makes is anonymous: no credential store (so no
/// stored password answers an authentication challenge) and no cookies. The
/// feed is public; there is nothing to authenticate.
private func anonymousConfiguration() -> URLSessionConfiguration {
    let config = SecureModeBlockingProtocol.harden(URLSessionConfiguration.default)
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    return config
}

/// Follows a redirect only where the feed allows (`UpdateFeed.allowsRedirect`:
/// HTTPS, GitHub's hosts for the built-in feeds). GitHub answers a release
/// download with a redirect to its asset host; a redirect anywhere else is
/// not followed, and the request ends with the redirect's own status.
private final class FeedRedirectPolicy: NSObject, URLSessionTaskDelegate {
    let feed: UpdateFeed

    init(feed: UpdateFeed) { self.feed = feed }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if feed.allowsRedirect(to: request.url) {
            completionHandler(request)
        } else {
            NSLog("Updater: not following a redirect to %@", request.url?.absoluteString ?? "<none>")
            completionHandler(nil)
        }
    }
}

// MARK: - Progress-reporting downloader

/// One-shot download that streams to disk (no whole-file buffering in RAM) and
/// reports a 0...1 fraction as bytes arrive, so the update sheet's progress bar
/// actually advances. Redirects follow the same rule as `FeedRedirectPolicy`.
private final class ProgressDownloader: NSObject, URLSessionDownloadDelegate {
    private let onProgress: (Double) -> Void
    private let feed: UpdateFeed
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var session: URLSession!

    /// The redirect that was not followed, if any. Written on the session's
    /// queue before the continuation resumes, read after it.
    private(set) var refusedRedirect: URL?

    init(feed: UpdateFeed, onProgress: @escaping (Double) -> Void) {
        self.feed = feed
        self.onProgress = onProgress
        super.init()
        session = URLSession(configuration: anonymousConfiguration(), delegate: self, delegateQueue: nil)
    }

    /// Downloads `request` to a stable temp file and returns it together with the
    /// HTTP response (so the caller can still inspect the status code).
    func download(_ request: URLRequest) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            session.downloadTask(with: request).resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if feed.allowsRedirect(to: request.url) {
            completionHandler(request)
        } else {
            NSLog("Updater: not following a download redirect to %@", request.url?.absoluteString ?? "<none>")
            refusedRedirect = request.url
            completionHandler(nil)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }   // unknown length → leave indeterminate
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // The system deletes `location` as soon as this returns, so move it to a
        // stable path synchronously here.
        let response = downloadTask.response ?? URLResponse()
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaSubUpdate-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: stable)
            try FileManager.default.moveItem(at: location, to: stable)
            continuation?.resume(returning: (stable, response))
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // didFinishDownloadingTo already resumed on success; only surface errors.
        guard let error else { return }
        continuation?.resume(throwing: error)
        continuation = nil
        session.finishTasksAndInvalidate()
    }
}

// MARK: - Update manager

/// The last steps of an update, in their order: the app is asked what it
/// asks on Quit; on a yes the helper that swaps the bundle is started; the
/// app is told it is about to end, so that what it does when it quits is
/// done on this road too; and the process ends.
///
/// The order is the point. The helper waits for this process to end and
/// then replaces the app: started before the question, a "no" would leave
/// it waiting to swap the app at the next quit, whenever that is. And the
/// app is told only once nothing can fail any more — a helper that cannot
/// be started leaves an app that goes on running, with its exports.
enum UpdateQuitGate {
    /// False when the app answered no: nothing was started and nothing ends.
    @MainActor
    static func run(mayQuit: (@MainActor () -> Bool)?,
                    startHelper: () throws -> Void,
                    willQuit: (@MainActor () -> Void)?,
                    end: () -> Void) throws -> Bool {
        guard mayQuit?() ?? true else { return false }
        try startHelper()
        willQuit?()
        end()
        return true
    }
}

@MainActor
public final class UpdateManager: ObservableObject {

    /// The feed this updater follows: its appcasts, release notes and the
    /// only place it downloads from. See `UpdateFeed`.
    public let feed: UpdateFeed

    /// Anonymous, Secure Mode–aware, redirects limited to the feed's hosts.
    private let session: URLSession

    /// The updater is created by each app's `@main` scene. AlphaSUB and
    /// AlphaDCP use their built-in feed, chosen by bundle identifier; another
    /// app passes its own (`UpdateFeed.gitHub(product:repository:…)`).
    public init(feed: UpdateFeed = .forRunningApp) {
        self.feed = feed
        session = URLSession(configuration: anonymousConfiguration(),
                             delegate: FeedRedirectPolicy(feed: feed), delegateQueue: nil)
    }

    deinit { session.finishTasksAndInvalidate() }

    /// The running app's display name, for anything the user reads.
    ///
    /// The update UI is shared by both products, so a literal "AlphaSub" here
    /// tells an AlphaDCP user that "AlphaSub 1.0.0 is available" — naming an
    /// app they did not install, about an update they did. Read from the
    /// bundle rather than from the feed, so it stays right for any app built
    /// from this package.
    static var productDisplayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? "AlphaSUB"
    }

    /// The appcast matching the user's chosen update channel.
    var currentAppcastURL: URL { feed.appcast(for: UpdateChannel.current) }

    private static func request(_ url: URL,
                                cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy) -> URLRequest {
        var req = URLRequest(url: url)
        req.cachePolicy = cachePolicy
        return req
    }

    /// Fetch every published release's notes, newest first, from the feed's
    /// public releases API. Drafts and other products' releases are skipped;
    /// pre-releases are kept but flagged. Returns what the appcasts alone
    /// give on any failure, so the viewer can show a friendly state rather
    /// than crash.
    func fetchAllReleaseNotes() async -> [ReleaseNote] {
        var notes: [ReleaseNote] = []
        if let api = feed.releasesAPI {
            do {
                var req = Self.request(api, cachePolicy: .reloadIgnoringLocalCacheData)
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await session.data(for: req)
                try Self.requireOK(response, what: "release notes")
                notes = try feed.ownReleases(fromReleasesJSON: data).map { r in
                    ReleaseNote(id: r.tag, version: r.version, title: r.title, body: r.notes,
                                date: r.date, prerelease: r.prerelease)
                }
            } catch {
                NSLog("%@: failed to fetch release notes: %@", Self.productDisplayName, error.localizedDescription)
            }
        }
        return await mergingAppcastNotes(into: notes)
    }

    /// The newest version is often live in the appcast before (or without) a
    /// matching entry in the releases API. Without this the viewer showed
    /// every version *except* the one the update window was offering. Both
    /// channels' appcasts are consulted so a beta build's notes aren't
    /// missing either.
    private func mergingAppcastNotes(into notes: [ReleaseNote]) async -> [ReleaseNote] {
        var merged = notes
        var known = Set(notes.map(\.version))
        for (url, isBeta) in [(feed.stableAppcast, false), (feed.betaAppcast, true)] {
            guard let info = try? await fetchAppcast(url) else { continue }
            let version = info.build?.isEmpty == false ? info.build! : info.version
            guard !known.contains(version) else { continue }
            known.insert(version)
            merged.insert(ReleaseNote(
                id: "v\(version)",
                version: version,
                title: "\(Self.productDisplayName) \(version)",
                body: (info.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                date: "",
                prerelease: isBeta), at: 0)
        }
        // Newest first. Versions the appcast supplied have no date, so sort on
        // the version itself rather than the publication date.
        return merged.sorted { VersionComparator.isNewer($0.version, than: $1.version) }
    }

    private func fetchAppcast(_ url: URL) async throws -> UpdateInfo {
        let (data, response) = try await session.data(
            for: Self.request(url, cachePolicy: .reloadIgnoringLocalCacheData))
        try Self.requireOK(response, what: "update feed")
        return try JSONDecoder().decode(UpdateInfo.self, from: data)
    }

    /// A feed answer other than 200 — a 404 for an appcast not yet published,
    /// a redirect that was not followed, GitHub's rate limit — is an error
    /// that says so, not a JSON decoding error about whatever page came back.
    private static func requireOK(_ response: URLResponse, what: String) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        throw UpdateError.message("The \(what) answered HTTP \(http.statusCode).")
    }

    public enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateInfo)
        case downloading(Double)     // 0...1
        case installing
        case failed(String)
    }

    @Published public var phase: Phase = .idle
    @Published public var showingSheet = false
    @Published public var showingBetaRevertSheet = false

    /// What the app asks before it quits — an export still running, unsaved
    /// changes. Installing an update ends the process with `exit(0)`, which
    /// passes every question Quit would have asked: an export went with it
    /// without a word. Asked once the update is downloaded and checked, just
    /// before the swap; false leaves the app running, nothing installed, and
    /// the update on offer as it was.
    public var mayQuitToInstall: (@MainActor () -> Bool)?
    /// Run once the answer is yes and the swap is under way, just before the
    /// process ends: what the app does when it quits.
    /// `applicationWillTerminate` is not called on this road.
    public var willQuitToInstall: (@MainActor () -> Void)?

    private var didAutoCheck = false

    /// Whether the build now on offer came from a deliberate channel switch.
    /// Only then may the installed build be other than strictly newer than
    /// this one — see `UpdateVersionGate`.
    private var offerIsAcrossChannels = false

    public var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    // MARK: Check

    /// Silent background check (on launch). Only surfaces UI if an update exists.
    public func checkOnLaunch() {
        guard !didAutoCheck else { return }
        didAutoCheck = true
        CrashDetector.recordLaunchStart()
        // Automatic path: silently skip in Secure Mode (no UI, no network).
        guard !SecureMode.isEnabled else { return }
        check(userInitiated: false)
    }

    public func check(userInitiated: Bool, crossChannel: Bool = false) {
        if SecureMode.isEnabled {
            if userInitiated {
                phase = .failed(SecureMode.blockedMessage(
                    feature: String(localized: "Checking for updates")))
                showingSheet = true
            }
            return
        }
        phase = .checking
        if userInitiated { showingSheet = true }

        Task {
            do {
                let info = try await fetchAppcast(currentAppcastURL)

                // A routine check only offers strictly-newer builds; a channel
                // switch (crossChannel) offers the target channel's current
                // build whenever it differs. See VersionComparator.shouldOfferUpdate.
                let shouldOffer = VersionComparator.shouldOfferUpdate(
                    candidate: info.version, current: currentVersion, crossChannel: crossChannel)
                if shouldOffer {
                    offerIsAcrossChannels = crossChannel
                    phase = .available(info)
                    showingSheet = true          // surface even if launched silently
                } else {
                    phase = .upToDate
                }
            } catch {
                phase = .failed(String(localized: "Couldn't check for updates: \(error.localizedDescription)"))
            }
        }
    }

    /// Switch the active update channel and immediately check for an update on
    /// the new channel.
    func switchChannel(to channel: UpdateChannel) {
        UpdateChannel.current = channel
        check(userInitiated: true, crossChannel: true)
    }

    // MARK: Download + install

    func downloadAndInstall(_ info: UpdateInfo) {
        guard !SecureMode.isEnabled else {
            phase = .failed(SecureMode.blockedMessage(
                feature: String(localized: "Downloading updates")))
            return
        }
        guard let url = URL(string: info.url) else {
            phase = .failed(String(localized: "The update URL is invalid."))
            return
        }
        // Only from where this app's releases are published (for the built-in
        // feeds, github.com/cobaltfilms/AlphaSub/releases/download/). Whoever
        // can change an appcast cannot point it anywhere else — and even from
        // there, nothing is installed that fails the checks below.
        guard feed.allowsDownload(url) else {
            NSLog("Updater: refusing a download outside %@: %@",
                  feed.downloadPrefix.absoluteString, info.url)
            phase = .failed(String(localized:
                "The update is not hosted where this app's releases are published, and was not downloaded."))
            return
        }
        // An update is installed only if it is signed by the same team as
        // this build (H1). A build with no Team ID — ad hoc, development —
        // has nothing to compare with: it sends the operator to the release
        // page instead of installing whatever was downloaded.
        guard let team = UpdateSignatureVerifier.runningTeamIdentifier(),
              let bundleID = Bundle.main.bundleIdentifier else {
            NSWorkspace.shared.open(UpdateReleasePage.url(forDownload: url, fallback: feed.releasesPage))
            phase = .failed(String(localized:
                "This build is not signed with a Developer ID, so it cannot install updates itself. The release page has been opened in your browser."))
            return
        }
        phase = .downloading(0)
        let running = currentVersion
        let acrossChannels = offerIsAcrossChannels

        Task {
            do {
                let zipURL = try await download(from: url)
                phase = .installing
                let appURL = try unzipApp(at: zipURL)
                try verifySignature(of: appURL, bundleIdentifier: bundleID, team: team)
                try verifyVersion(of: appURL, offered: info.version, running: running,
                                  acrossChannels: acrossChannels)
                let ending = try UpdateQuitGate.run(
                    mayQuit: mayQuitToInstall,
                    startHelper: { try self.startInstallHelper(replacingWith: appURL) },
                    willQuit: willQuitToInstall,
                    // exit(0) and not NSApp.terminate(): terminate() goes
                    // through the normal shutdown path and can get stuck on
                    // a sheet. The questions it would ask were asked above.
                    end: { exit(0) })
                // The app was kept open: the update is still on offer, to
                // be installed when the operator is ready to quit. Nothing
                // of this download is kept; the next Install fetches it again.
                if !ending {
                    try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
                    try? FileManager.default.removeItem(at: zipURL)
                    phase = .available(info)
                }
            } catch {
                phase = .failed(String(localized: "Update failed: \(error.localizedDescription)"))
            }
        }
    }

    /// Refuses a downloaded bundle that is not this app, signed by this app's
    /// team with a notarized Developer ID certificate — see
    /// `UpdateSignatureVerifier`. The identity check in `locateApp` reads
    /// Info.plist, which anyone can write; this one reads the signature.
    private func verifySignature(of appURL: URL, bundleIdentifier: String, team: String) throws {
        do {
            try UpdateSignatureVerifier.verify(appAt: appURL, bundleIdentifier: bundleIdentifier,
                                               teamIdentifier: team)
        } catch {
            NSLog("Updater: refusing to install — signature check failed: %@",
                  error.localizedDescription)
            try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
            throw UpdateError.message(String(localized:
                "The downloaded update is not signed by this app's developer and was not installed."))
        }
    }

    /// Refuses a genuine but older build offered under a newer version number
    /// — see `UpdateVersionGate`. The version is the bundle's own, read from
    /// the Info.plist its signature seals, so this runs after
    /// `verifySignature` and never before.
    private func verifyVersion(of appURL: URL, offered: String, running: String,
                               acrossChannels: Bool) throws {
        do {
            try UpdateVersionGate.check(bundleVersion: UpdateVersionGate.version(ofAppAt: appURL),
                                        offered: offered, running: running,
                                        acrossChannels: acrossChannels)
        } catch {
            NSLog("Updater: refusing to install — %@", error.localizedDescription)
            try? FileManager.default.removeItem(at: appURL.deletingLastPathComponent())
            throw UpdateError.message(String(localized:
                "The downloaded update is not the version that was offered and was not installed."))
        }
    }

    private func download(from url: URL) async throws -> URL {
        // Stream to disk via a download task so we can report progress as bytes
        // arrive (the sheet's ProgressView binds to `phase`'s fraction) and so
        // we can still inspect the HTTP status: a 404 on a missing release is
        // not the same problem as a damaged download, and the user message
        // should reflect that.
        let req = Self.request(url)
        let downloader = ProgressDownloader(feed: feed) { [weak self] fraction in
            Task { @MainActor in
                guard let self else { return }
                // Only advance while still downloading; ignore late callbacks
                // that arrive after we've moved on to .installing/.failed.
                if case .downloading = self.phase {
                    self.phase = .downloading(fraction)
                }
            }
        }
        let (dest, response) = try await downloader.download(req)

        if let refused = downloader.refusedRedirect {
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.message(String(localized:
                "The download was redirected to an unexpected address (\(refused.host ?? refused.absoluteString)) and was stopped. The update can be downloaded by hand from the release page."))
        }

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.message(
                "The update server returned HTTP \(http.statusCode) for the update package. "
                + "The release may have been removed or the URL in appcast.json is wrong."
            )
        }

        // An error page or a 404 body is not a zip. Catch it here so the user
        // gets a clear message rather than a cryptic unzip error. A real zip
        // starts with the "PK" magic bytes.
        var head = Data()
        if let handle = try? FileHandle(forReadingFrom: dest) {
            head = (try? handle.read(upToCount: 200)) ?? Data()
            try? handle.close()
        }
        if head.prefix(2) != Data([0x50, 0x4B]) {
            let preview = String(data: head.prefix(120), encoding: .utf8) ?? ""
            let detail = preview.isEmpty ? "" : " (server said: \(preview.prefix(80)))"
            try? FileManager.default.removeItem(at: dest)
            throw UpdateError.message(
                "The download wasn't a valid update package"
                + " — the server may have returned an error page."
                + " Please try again later." + detail
            )
        }
        return dest
    }

    /// Unzip with `ditto` (handles macOS zips, preserves bundle structure).
    private func unzipApp(at zipURL: URL) throws -> URL {
        let outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaSubUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", zipURL.path, outDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw UpdateError.message(String(localized: "Could not unpack the downloaded update."))
        }

        // Find the replacement bundle inside the unpacked folder.
        return try locateApp(in: outDir)
    }

    /// Locate the replacement bundle inside an unpacked update, and prove it is
    /// actually *this* application before it can be swapped in.
    ///
    /// Matching on file name alone is not sufficient. `startInstallHelper(replacingWith:)`
    /// copies whatever this returns over `Bundle.main.bundleURL`, so any archive
    /// that merely happens to contain a bundle with the expected name would be
    /// installed over the running app unchecked. Every candidate is therefore
    /// verified against the running bundle identifier, and a mismatch is a hard
    /// failure rather than a silent skip — a wrong appcast feed or a tampered
    /// payload must never reach the swap.
    ///
    /// The expected name is derived from `Bundle.main` rather than hardcoded, so
    /// this stays correct for any app built from this package.
    private func locateApp(in dir: URL) throws -> URL {
        let fm = FileManager.default
        let expectedName = Bundle.main.bundleURL.lastPathComponent
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            throw UpdateError.message(String(localized: "Could not read the unpacked update."))
        }

        var urls = items.filter { $0.pathExtension == "app" }
        // Look one level down (zips sometimes wrap the app in a folder).
        for sub in items where (try? sub.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            urls += (try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil))?
                .filter { $0.pathExtension == "app" } ?? []
        }

        // The selection rule itself lives in Core so it can be unit-tested; the
        // app target has none. Here we only do the I/O it needs.
        let candidates = urls.map {
            UpdateBundleSelector.Candidate(
                name: $0.lastPathComponent,
                bundleIdentifier: Bundle(url: $0)?.bundleIdentifier
            )
        }

        switch UpdateBundleSelector.select(from: candidates,
                                           expectedName: expectedName,
                                           runningIdentifier: Bundle.main.bundleIdentifier) {
        case .success(let index):
            return urls[index]

        case .failure(.noBundleFound):
            // Name the bundle we were actually looking for. Hardcoding
            // "AlphaSub.app" here would tell an AlphaDCP user their update was
            // missing an app they have never heard of.
            throw UpdateError.message(String(localized: "The update didn't contain \(expectedName)."))

        case .failure(.identityMismatch(let found)):
            NSLog("Updater: refusing to install — downloaded bundle id %@ does not match running app id %@",
                  found ?? "<unreadable>", Bundle.main.bundleIdentifier ?? "<unknown>")
            throw UpdateError.message(String(localized:
                "The downloaded update is for a different application and was not installed."))

        case .failure(.unknownRunningIdentity):
            NSLog("Updater: refusing to install — running app has no readable bundle identifier")
            throw UpdateError.message(String(localized:
                "The downloaded update is for a different application and was not installed."))
        }
    }

    /// Swap the running bundle with the new one and relaunch, via a detached
    /// helper script that waits for this process to quit first.
    ///
    /// The script moves the old bundle aside first (so the running binary's
    /// inode stays alive even after the directory entry is renamed), then
    /// copies the new app into the original path, then launches it. This
    /// avoids file-lock races where rm -rf on the running app fails silently.
    /// The old ".old" bundle is cleaned up after the new app starts.
    private func startInstallHelper(replacingWith newApp: URL) throws {
        // The script text is constant and every path is an argument (L7):
        // it used to splice the paths into double-quoted shell, and log to
        // /tmp/alphasub-update-<pid>.log, a name any account could plant a
        // link at. Script and log now live in the per-user temporary folder
        // under random names. `newApp` has passed `verifySignature` already.
        let (scriptURL, logURL) = try UpdateHelperScript.prepare(
            in: FileManager.default.temporaryDirectory)

        // Launch the script in a background subshell so it is NOT a child
        // of this process. When the process ends, the subshell survives
        // because it was backgrounded inside bash -c.
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
        launcher.arguments = UpdateHelperScript.launchArguments(
            script: scriptURL, pid: ProcessInfo.processInfo.processIdentifier,
            installed: Bundle.main.bundleURL, replacement: newApp, log: logURL)
        try launcher.run()

        // Give the helper a moment to enter its wait loop. The caller ends
        // the process next (`UpdateQuitGate.run`).
        Thread.sleep(forTimeInterval: 0.5)
    }

    // MARK: Version compare

    /// True if `candidate` is a strictly higher version than `current`.
    ///
    /// Supports stable versions such as "1.0.0" and prerelease builds such as
    /// "1.0.0b1" or "1.0.0b2". A stable release with the same numeric base is
    /// always newer than any prerelease of that base ("1.0.0" > "1.0.0b3"),
    /// and prereleases compare numerically/lexicographically by their tag
    /// ("1.0.0b2" > "1.0.0b1").
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        VersionComparator.isNewer(candidate, than: current)
    }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }
}

// MARK: - Update sheet

public struct UpdateSheet: View {
    @ObservedObject var updater: UpdateManager

    public init(updater: UpdateManager) { self.updater = updater }
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text(title).font(.headline)
            }

            content

            HStack {
                Spacer()
                buttons
            }

            Divider()

            channelFooter
        }
        .padding(20)
        .frame(width: 460)
    }

    private var iconName: String {
        switch updater.phase {
        case .available:           return "arrow.down.circle.fill"
        case .failed:              return "exclamationmark.triangle.fill"
        case .upToDate:            return "checkmark.circle.fill"
        default:                   return "arrow.triangle.2.circlepath"
        }
    }

    private var title: String {
        switch updater.phase {
        case .checking:            return String(localized: "Checking for Updates…")
        case .upToDate:            return String(localized: "You're up to date")
        case .available(let i):    return String(localized: "\(UpdateManager.productDisplayName) \(i.version) is available")
        case .downloading:         return String(localized: "Downloading update…")
        case .installing:          return String(localized: "Installing…")
        case .failed:              return String(localized: "Update problem")
        case .idle:                return String(localized: "Updates")
        }
    }

    @ViewBuilder private var content: some View {
        switch updater.phase {
        case .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            Text("\(UpdateManager.productDisplayName) \(updater.currentVersion) is the latest version.")
                .font(.callout).foregroundStyle(.secondary)
        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                let buildSuffix = info.build.map { " (\($0))" } ?? ""
                Text("You have \(updater.currentVersion). Update to \(info.version)\(buildSuffix).")
                    .font(.callout).foregroundStyle(.secondary)
                if let notes = info.notes, !notes.isEmpty {
                    ScrollView {
                        // Same renderer as the all-versions viewer, so the
                        // notes read as prose here too instead of showing raw
                        // "##" and "-" markup (issue #47).
                        MarkdownNotes(text: notes)
                    }
                    .frame(maxHeight: 160)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        case .downloading(let p):
            ProgressView(value: p) { Text("Downloading…").font(.caption) }
        case .installing:
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Installing and relaunching…").font(.callout) }
        case .failed(let msg):
            Text(msg).font(.callout).foregroundStyle(.secondary)
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.phase {
        case .available(let info):
            // The notes are themselves a sheet, and a sheet can't be attached to
            // a sheet — close this one first, then present on the window behind.
            Button("All Release Notes\u{2026}") {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    ReleaseNotesWindowController.shared.show(updater: updater)
                }
            }
            Button("Later") { dismiss() }
            Button("Download & Install") { updater.downloadAndInstall(info) }
                .keyboardShortcut(.defaultAction)
        case .downloading, .installing:
            Button("Cancel") { dismiss() }.disabled(true)
        case .failed:
            Button("Close") { dismiss() }
            Button("Retry") { updater.check(userInitiated: true) }
        default:
            Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var channelFooter: some View {
        HStack(spacing: 12) {
            Text("Update channel:")
                .font(.callout)
                .foregroundStyle(.secondary)
            Picker("", selection: Binding(
                get: { UpdateChannel.current },
                set: { newChannel in
                    guard newChannel != UpdateChannel.current else { return }
                    updater.switchChannel(to: newChannel)
                }
            )) {
                ForEach(UpdateChannel.allCases) { channel in
                    Text(channel.label).tag(channel)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 140)
            .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

// MARK: - Crash detector

/// Tracks consecutive unclean launches so a beta user can be offered a quick
/// revert to stable updates after repeated crashes.
public enum CrashDetector {
    private static let lastCleanExitKey = "com.alphasub.lastLaunchCleanExit"
    private static let crashCountKey    = "com.alphasub.consecutiveCrashCount"

    /// Call once near the start of `applicationDidFinishLaunching`. If the
    /// previous launch did not record a clean exit, this increments the crash
    /// counter. A clean-exit listener resets it at termination.
    static func recordLaunchStart() {
        let wasClean = UserDefaults.standard.object(forKey: lastCleanExitKey) as? Bool ?? true
        if wasClean {
            UserDefaults.standard.setValue(0, forKey: crashCountKey)
        } else {
            let count = UserDefaults.standard.integer(forKey: crashCountKey) + 1
            UserDefaults.standard.setValue(count, forKey: crashCountKey)
        }
        // Mark this launch as not-yet-clean until termination is reached.
        UserDefaults.standard.setValue(false, forKey: lastCleanExitKey)
    }

    /// Call from `applicationWillTerminate` or the equivalent notification.
    public static func recordCleanExit() {
        UserDefaults.standard.setValue(true, forKey: lastCleanExitKey)
        UserDefaults.standard.setValue(0, forKey: crashCountKey)
    }

    /// Number of consecutive launches that did not record a clean exit.
    static var consecutiveCrashCount: Int {
        UserDefaults.standard.integer(forKey: crashCountKey)
    }

    /// True when beta users should be prompted to revert to stable updates.
    public static var shouldOfferBetaRevert: Bool {
        UpdateChannel.current == .beta && consecutiveCrashCount >= 2
    }

    /// Reset the counter, e.g. after the user has been shown the revert offer
    /// or has explicitly kept the beta channel.
    static func resetCounter() {
        UserDefaults.standard.setValue(0, forKey: crashCountKey)
    }
}

// MARK: - Beta revert sheet

public struct BetaRevertSheet: View {
    @ObservedObject var updater: UpdateManager

    public init(updater: UpdateManager) { self.updater = updater }
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text("Beta updates crashed").font(.headline)
            }

            Text("\(UpdateManager.productDisplayName) quit unexpectedly twice in a row while using beta updates. Would you like to switch back to stable updates?")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Keep Beta") {
                    CrashDetector.resetCounter()
                    dismiss()
                }
                Button("Revert to Stable") {
                    CrashDetector.resetCounter()
                    updater.switchChannel(to: .stable)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
