import Foundation
import AlphaSubCore

// MARK: - DCP QC via ClairMeta
//
// ClairMeta is the open-source DCP validator cinema servers' behaviour is
// modelled on. It is LGPL Python, invoked purely as a subprocess (never
// linked). AlphaSub can run it automatically right after authoring a DCP, or
// on demand against any package folder.

public enum DCPValidator {
    public struct Finding: Identifiable, Sendable {
        public let id = UUID()
        public let check: String
        public let message: String

        public init(check: String, message: String) {
            self.check = check
            self.message = message
        }
    }

    /// True when a ClairMeta "PKL AnnotationText mismatch" finding is that
    /// checker's own multi-CPL false positive rather than a real defect.
    ///
    /// ClairMeta formats the finding as
    /// `… mismatch : <ContentTitleText> / <PKL AnnotationText>`. Its multi-CPL
    /// rule is `ContentTitleText.startswith(AnnotationText)` — so a finding
    /// whose two halves satisfy exactly that rule is one the checker raised
    /// *after* its own condition passed. An annotation that is not a prefix of
    /// the title is a genuine mismatch and is left alone.
    ///
    /// Only meaningful for a package with more than one CPL: with a single CPL
    /// the standard does constrain the two to be equal, and a prefix is a real
    /// finding. The caller checks the count.
    public static func isMultiCPLAnnotationFalsePositive(_ message: String) -> Bool {
        guard message.contains("PKL AnnotationText mismatch"),
              let separator = message.range(of: " : ") else { return false }
        let parts = message[separator.upperBound...].components(separatedBy: " / ")
        guard parts.count == 2 else { return false }
        let title = parts[0], annotation = parts[1]
        return !annotation.isEmpty && title != annotation && title.hasPrefix(annotation)
    }

    public enum ValidatorError: LocalizedError {
        case notInstalled
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                return String(localized: "ClairMeta is not installed. Install it with:  pip3 install clairmeta")
            case .failed(let m):
                return String(localized: "DCP validation could not run: \(m)")
            }
        }
    }

    // MARK: The interpreter the app ships

    /// Where a build that carries its own ClairMeta keeps it, under any of the
    /// app's resource roots: a relocatable CPython with ClairMeta installed.
    static let bundledRuntimeDirectory = "clairmeta-runtime"

    /// The bundled interpreter, when this build has one and this Mac can run
    /// it.
    ///
    /// QC answered "ClairMeta not found" on a finishing suite that had every
    /// reason to be able to run it: nobody had been through File ▸ Install
    /// ClairMeta on that Mac, and nothing said they had to. AlphaDCP now ships
    /// the interpreter. It is arm64, like the other bundled helpers, so on an
    /// Intel Mac this is nil and the candidates below are what there is —
    /// `canExecute`, not the +x bit, for the reason given in
    /// `bundledAsdcpDirectory`.
    public static func bundledPython(in roots: [URL] = AppPaths.bundledToolRoots) -> String? {
        for root in roots {
            let python = root.appendingPathComponent(bundledRuntimeDirectory, isDirectory: true)
                .appendingPathComponent("bin/python3").path
            if ExecutableArchitecture.canExecute(atPath: python) { return python }
        }
        return nil
    }

    /// Whether `python` is the interpreter inside the app bundle.
    static func isBundledPython(_ python: String) -> Bool {
        python.contains("/\(bundledRuntimeDirectory)/bin/")
    }

    /// Interpreter flags that go before `-c`.
    ///
    /// For the bundled interpreter: `-B`, because Python writes `__pycache__`
    /// beside a module it had to compile, and beside these modules is inside a
    /// signed app — one stray file there and the bundle no longer matches its
    /// seal. `-s`, so a package in the user's own site-packages cannot shadow
    /// the ClairMeta this build was tested with. Any other interpreter is the
    /// operator's and runs as they set it up.
    static func interpreterFlags(for python: String) -> [String] {
        isBundledPython(python) ? ["-B", "-s"] : []
    }

    /// Candidate python interpreters, most-specific first.
    static func pythonCandidates(bundled: String? = bundledPython()) -> [String] {
        // The app's own first: it is the one this build was tested with, and
        // it makes QC answer the same on every Mac the app is copied to.
        var paths = [bundled].compactMap { $0 } + [
            // The environment the app installs into (File ▸ Install ClairMeta)
            // comes first: it is the one whose contents this app knows, and
            // preferring it means an operator who just installed gets that
            // version rather than an older one left on the machine.
            ClairMetaInstaller.venvPython,
            "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]
        if let env = ProcessInfo.processInfo.environment["PATH"] {
            for dir in env.split(separator: ":") {
                paths.append("\(dir)/python3")
            }
        }
        return paths
    }

    /// The first python3 that can import clairmeta, if any. The first call
    /// spawns a probe subprocess per candidate (worst case ~1 s each) and
    /// blocks until it exits — the result is then cached process-wide.
    /// Never call this from a SwiftUI body: a blocking wait inside body
    /// evaluation re-enters the run loop mid-render, which AttributeGraph
    /// reports as a cycle and freezes the view's future updates. Bodies use
    /// `isAvailable` (cache-only); `warmUp()` pre-fills the cache off-thread.
    public static func resolvePython() -> String? {
        pythonLock.lock()
        if let cached = cachedPython {
            pythonLock.unlock()
            return cached
        }
        pythonLock.unlock()
        let found = reallyResolvePython()
        pythonLock.lock()
        cachedPython = .some(found)
        pythonLock.unlock()
        return found
    }

    /// Resolution cache. Outer nil = not resolved yet; inner nil = resolved,
    /// no clairmeta-capable python found. Guarded because resolution can
    /// finish on a background thread (`warmUp`) while the UI reads it.
    private static var cachedPython: String??
    private static let pythonLock = NSLock()

    /// True when a clairmeta-capable python has been found. Body-safe: never
    /// spawns a process — reads the cache warmed by `warmUp()` (app launch)
    /// or by an actual validation run. Reports false while the first
    /// resolution is still in flight.
    public static var isAvailable: Bool {
        pythonLock.lock(); defer { pythonLock.unlock() }
        return (cachedPython ?? nil) != nil
    }

    /// Pre-resolves the python on a background thread (once), so the QC
    /// section's `isAvailable` never blocks a view body. Called at launch.
    public static func warmUp() {
        pythonLock.lock()
        let started = cachedPython != nil
        pythonLock.unlock()
        guard !started else { return }
        Task.detached(priority: .utility) {
            _ = resolvePython()
        }
    }

    /// Forget which interpreter was found, so the next probe looks again.
    ///
    /// Installing or removing ClairMeta changes the answer, and the cache is
    /// deliberately sticky about "none found" — without this, a successful
    /// install would still report the validator as unavailable until relaunch.
    public static func invalidatePythonCache() {
        pythonLock.lock()
        cachedPython = nil
        pythonLock.unlock()
    }

    /// Fresh re-scan for the action path (the user may have installed
    /// clairmeta since launch) — updates the cache on success AND failure.
    private static func forceResolvePython() -> String? {
        let found = reallyResolvePython()
        pythonLock.lock()
        cachedPython = .some(found)
        pythonLock.unlock()
        return found
    }

    /// The uncached probe: spawn `python3 -c "import clairmeta"` per
    /// candidate and block on it. Main-thread callers must be action paths
    /// only (never view bodies).
    private static func reallyResolvePython() -> String? {
        for py in pythonCandidates() where FileManager.default.isExecutableFile(atPath: py) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: py)
            p.arguments = interpreterFlags(for: py) + ["-c", "import clairmeta"]
            p.environment = environment(for: py)
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run(); p.waitUntilExit()
                if p.terminationStatus == 0 { return py }
            } catch { continue }
        }
        return nil
    }

    /// Whether a ClairMeta finding says an asdcp tool is missing — see the
    /// report parser: anything else, however much it says "ASDCP", is a
    /// finding about the package.
    static func isMissingToolMessage(_ message: String) -> Bool {
        let m = message.lowercased()
        return (m.contains("asdcp-info") || m.contains("asdcp-unwrap"))
            && (m.contains("not available") || m.contains("not found")
                || m.contains("no such file"))
    }

    /// Directory holding the bundled `asdcp-unwrap`/`asdcp-info`, if present.
    /// Probed the same way as FFTool's bundled binaries (app Resources / SPM
    /// resource bundle). nil → ClairMeta skips deep subtitle inspection.
    static func bundledAsdcpDirectory() -> String? {
        // The test hook that points the native readers at an asdcp-info points
        // ClairMeta at the tools beside it, so a QC run under test is the QC
        // the app runs. A test runner is not the app and has no tools of its
        // own to find.
        if let override = MXFProbe.asdcpInfoOverride {
            let dir = (override as NSString).deletingLastPathComponent
            if ExecutableArchitecture.canExecute(atPath: override),
               ExecutableArchitecture.canExecute(atPath: dir + "/asdcp-unwrap") {
                return dir
            }
        }
        for root in AppPaths.bundledToolRoots {
            let dir = root.appendingPathComponent("asdcp", isDirectory: true)
            // Both CLI tools must be present and runnable ON THIS MAC —
            // ClairMeta needs asdcp-info for probing and asdcp-unwrap for
            // subtitle extraction.
            //
            // `canExecute` rather than `isExecutableFile`: the bundled asdcp
            // is built for the host that packaged it, and the release machine
            // is Apple Silicon. On an Intel Mac the +x bit is still set, so
            // the old check claimed the arm64 binary was usable, every caller
            // took it, and the spawn died with "Bad CPU type in executable" —
            // while the `/usr/local/bin` Homebrew fallback each caller lists
            // for exactly this case sat unreachable behind it.
            let unwrap = dir.appendingPathComponent("asdcp-unwrap").path
            let info = dir.appendingPathComponent("asdcp-info").path
            if ExecutableArchitecture.canExecute(atPath: unwrap),
               ExecutableArchitecture.canExecute(atPath: info) {
                return dir.path
            }
        }
        return nil
    }

    /// A space-free directory from which `clairmeta` can be imported, or nil
    /// when the package already lives at a path without spaces.
    ///
    /// ClairMeta validates the CPL and PKL against the SMPTE schemas, and both
    /// of those schemas `<xs:import>` xmldsig-core-schema.xsd by *http URL*.
    /// Resolving that offline depends entirely on an XML catalog, which
    /// ClairMeta points libxml2 at by setting `XML_CATALOG_FILES` to a path
    /// derived from its own location (`clairmeta/utils/xml.py`).
    ///
    /// `XML_CATALOG_FILES` is a SPACE-SEPARATED LIST of catalogs, and this app
    /// installs its environment under `~/Library/Application Support/…`.
    /// libxml2 split that path on the space, found neither half, and loaded no
    /// catalog at all — so it tried to fetch the schema from w3.org, was
    /// blocked, skipped the import, and then `ds:Signature` resolved to
    /// nothing. Every CPL and every PKL, on every Mac (that directory always
    /// has a space), failed "XML syntax and structure check" with a schema
    /// error phrased as though the *package* were malformed.
    ///
    /// Pre-setting `XML_CATALOG_FILES` ourselves does not help: ClairMeta
    /// overwrites it for the duration of the validation. What we can change is
    /// the path it derives that value from. `__file__` is the sys.path entry a
    /// module was found under, not its realpath, so importing through a
    /// space-free symlink yields a space-free catalog path — and the catalog's
    /// relative schema URIs then resolve through the same symlink.
    ///
    /// Recreated on every run rather than cached: it must not outlive a
    /// ClairMeta reinstall that moved or replaced the package it points at.
    static func spaceFreeImportShim(python: String) -> String? {
        guard let packageDir = clairMetaPackageDirectory(python: python) else { return nil }
        return spaceFreeImportShim(forPackageAt: packageDir)
    }

    /// Where `import clairmeta` resolves to for a given interpreter.
    ///
    /// Asks the interpreter that will actually run rather than assuming the
    /// managed venv: `pythonCandidates` may well have picked a ClairMeta
    /// already on the machine, at a path of its own.
    private static func clairMetaPackageDirectory(python: String) -> String? {
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: python)
        probe.arguments = interpreterFlags(for: python)
            + ["-c", "import clairmeta, os; print(os.path.dirname(clairmeta.__file__))"]
        probe.environment = environment(for: python)
        let out = Pipe()
        probe.standardOutput = out
        probe.standardError = FileHandle.nullDevice
        // Read before waiting: the path is far smaller than the pipe buffer, but
        // the ordering is the same one that deadlocks the installer's pip runs.
        guard (try? probe.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        guard probe.terminationStatus == 0,
              let packageDir = String(data: data, encoding: .utf8)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !packageDir.isEmpty,
              FileManager.default.fileExists(atPath: packageDir)
        else { return nil }
        return packageDir
    }

    /// The directory to put first on PYTHONPATH so `packageDir` is imported
    /// under a path with no space in it, or nil when it needs no help.
    static func spaceFreeImportShim(forPackageAt packageDir: String) -> String? {
        // Already fine — a Homebrew or python.org install usually is. Leave
        // PYTHONPATH alone rather than inserting a shim nothing needs.
        guard packageDir.contains(" ") else { return nil }

        let fm = FileManager.default
        // Caches first so the link is inspectable when diagnosing a QC run;
        // the temporary directory is the fallback for a home directory that
        // itself contains a space, which would defeat the whole exercise.
        let roots = [
            fm.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("AlphaSub/ClairMetaImport", isDirectory: true),
            URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("AlphaSubClairMetaImport", isDirectory: true),
        ].compactMap { $0 }

        for root in roots where !root.path.contains(" ") {
            // Named after the package it stands in for: Python imports it by
            // that name, so the link must carry it.
            let link = root.appendingPathComponent(
                URL(fileURLWithPath: packageDir).lastPathComponent, isDirectory: false)
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                // `removeItem` on a symlink removes the link, not its target.
                if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil
                    || fm.fileExists(atPath: link.path) {
                    try fm.removeItem(at: link)
                }
                try fm.createSymbolicLink(at: link,
                                          withDestinationURL: URL(fileURLWithPath: packageDir))
                return root.path
            } catch { continue }
        }
        return nil
    }

    /// The environment `python` is launched in.
    ///
    /// The bundled interpreter finds its own standard library from where it
    /// sits; a PYTHONHOME or PYTHONPATH inherited from the shell that launched
    /// the app points it at another install's. Anyone else's interpreter keeps
    /// the environment it was given.
    static func environment(for python: String,
                            base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        if isBundledPython(python) {
            env["PYTHONHOME"] = nil
            env["PYTHONPATH"] = nil
            env["PYTHONDONTWRITEBYTECODE"] = "1"
        }
        return env
    }

    /// Emits `CLAIRMETA_JSON_START` then one JSON line: every check that ran
    /// (what it verifies, on what, against which clause, and what it raised)
    /// and a description of the package it ran on.
    ///
    /// Raw on purpose. What the findings *mean* — which family a check belongs
    /// to, which of ClairMeta's warnings is its own defect — is decided in
    /// `report(fromClairMetaOutput:)`, where it can be tested.
    static let script = """
    import sys, json, os, time
    r = {"toolError": None, "checks": [], "package": None, "cplCount": 0}

    # Progress, one JSON object per line on stderr (stdout carries the
    # report): the parse, each family of checks as it starts, and the bytes
    # hashed per file. Best effort - a failure here must not fail the QC.
    def emit(event):
        try:
            sys.stderr.write("CLAIRMETA_PROGRESS " + json.dumps(event) + "\\n")
            sys.stderr.flush()
        except Exception:
            pass

    try:
        import clairmeta
        from clairmeta.dcp import DCP
        try:
            from clairmeta import dcp_check as _dcp_check
            _original_run_checks = _dcp_check.CheckerBase.run_checks
            def _announced_run_checks(self):
                modules = list(self.check_modules.items())
                if not modules:
                    return _original_run_checks(self)
                for index, (name, checker) in enumerate(modules):
                    emit({"event": "module", "name": str(name), "index": index, "count": len(modules)})
                    self.checks += checker.run_checks()
                return self.checks
            _dcp_check.CheckerBase.run_checks = _announced_run_checks
        except Exception:
            pass
        last_hash_emit = [0.0]
        def on_hash(file_path, done, size, elapsed):
            now = time.time()
            if done >= size or now - last_hash_emit[0] >= 0.2:
                last_hash_emit[0] = now
                emit({"event": "hash", "file": os.path.basename(str(file_path)),
                      "done": int(done), "size": int(size)})
        emit({"event": "parsing"})
        d = DCP(sys.argv[1])
        d.parse()
        emit({"event": "parsed", "bytes": int(getattr(d, "size", 0) or 0),
              "files": len(getattr(d, "_list_files", []) or [])})
        status, report = d.check(hash_callback=on_hash)
        checks = list(report.checks)

        # Which family each check belongs to: the module that defines it. The
        # report is organised by these, and the function name alone does not
        # always say (check_xml_certif_... is a signature check).
        modules = {}
        try:
            import importlib
            from clairmeta.settings import DCP_CHECK_SETTINGS
            prefix = DCP_CHECK_SETTINGS["module_prefix"]
            for key in DCP_CHECK_SETTINGS["modules"]:
                try:
                    module = importlib.import_module("clairmeta." + prefix + key)
                    for attr in vars(module.Checker):
                        modules.setdefault(attr, key)
                except Exception:
                    pass
        except Exception:
            pass

        for check in checks:
            entry = {"id": check.name, "check": check.short_desc(),
                     "doc": check.doc or "", "module": modules.get(check.name, ""),
                     "bypass": bool(check.bypass), "messages": [],
                     # The package's own path stands for "the package"; anything
                     # else is a file or a certificate inside it.
                     "stack": ["" if s == d.path else str(s)
                               for s in (check.asset_stack or [])]}
            for err in check.errors:
                entry["messages"].append({
                    "level": str(getattr(err, "criticality", "ERROR")).lower(),
                    "message": err.message or ""})
            r["checks"].append(entry)

        def as_list(value):
            if value is None:
                return []
            return value if isinstance(value, list) else [value]

        try:
            r["cplCount"] = len(d.list_cpl)
        except Exception:
            pass

        # What was validated: the compositions and the files, for the report's
        # overview. Best effort - a package too broken to describe still gets
        # its checks reported.
        try:
            package = {"validator": "ClairMeta " + str(getattr(clairmeta, "__version__", "")).strip(),
                       "schema": str(getattr(d, "schema", "") or ""),
                       "type": str(getattr(d, "package_type", "") or ""),
                       "size": getattr(d, "size", None),
                       "files": len(getattr(d, "_list_files", []) or []),
                       "cpls": [], "assets": []}
            kinds = {}
            keys = ["Id", "ContentTitleText", "ContentKind", "IssueDate", "Issuer",
                    "Creator", "TotalDuration", "TotalTimeCodeDuration", "EditRate",
                    "FrameRate", "ScreenAspectRatio", "Resolution", "Stereoscopic",
                    "Encrypted", "ChannelCount", "ChannelConfiguration",
                    "SoundLanguage", "SubtitleLanguage", "OpenCaptionLanguage",
                    "ClosedCaptionLanguage", "Picture", "Sound", "Subtitle",
                    "OpenCaption", "ClosedCaption", "AuxData", "Markers",
                    "HighFrameRate"]
            for cpl in getattr(d, "_list_cpl", []) or []:
                info = cpl["Info"]["CompositionPlaylist"]
                reels = as_list(info.get("ReelList"))
                for reel in reels:
                    for kind, asset in (reel.get("Assets") or {}).items():
                        if isinstance(asset, dict) and asset.get("Id"):
                            kinds[asset["Id"]] = kind
                item = {k: info.get(k) for k in keys}
                item["FileName"] = cpl.get("FileName")
                item["Type"] = cpl.get("CPLType")
                item["Reels"] = len(reels)
                item["Signed"] = "Signature" in info
                kinds[info.get("Id")] = "CPL"
                package["cpls"].append(item)
            verified = {}
            for check in checks:
                if (check.name == "check_assets_pkl_hash" and not check.bypass
                        and check.asset_stack):
                    verified[str(check.asset_stack[-1])] = not check.errors
            package["pkls"] = [str(pkl.get("FileName") or "")
                               for pkl in getattr(d, "_list_pkl", []) or []]
            for pkl in getattr(d, "_list_pkl", []) or []:
                info = pkl["Info"]["PackingList"]
                for asset in as_list((info.get("AssetList") or {}).get("Asset")):
                    path = asset.get("Path") or asset.get("OriginalFileName") or ""
                    package["assets"].append({
                        "id": asset.get("Id"), "path": path,
                        "type": asset.get("Type"), "size": asset.get("Size"),
                        "kind": kinds.get(asset.get("Id"), ""),
                        "hash": verified.get(path)})
            r["package"] = package
        except Exception:
            pass
    except Exception as e:
        r["toolError"] = str(e)
    print("CLAIRMETA_JSON_START")
    print(json.dumps(r, default=str))
    """

    /// Runs ClairMeta against a DCP package folder.
    ///
    /// - Parameter deepAnalysis: when true (default), the bundled asdcp-unwrap
    ///   and asdcp-info CLI tools are put on the ClairMeta subprocess PATH so
    ///   ClairMeta can do the deep subtitle-content inspection (unwrapping the
    ///   UNENCRYPTED subtitle MXFs and probing them). When false, the tools
    ///   are withheld and ClairMeta skips that inspection — yielding fewer
    ///   checks but a much faster run. Useful for a quick schema/signature
    ///   sanity check.
    ///
    /// - Parameter progress: called, on a background thread, as ClairMeta
    ///   parses the package, starts each family of checks and hashes each
    ///   file. Cancelling the calling task stops ClairMeta and throws
    ///   `CancellationError`.
    public static func validate(packageURL: URL, deepAnalysis: Bool = true,
                                progress: (@Sendable (ClairMetaProgress) -> Void)? = nil) async throws -> Report {
        // Fresh re-scan (not the cache): an explicit QC run is the moment a
        // user who just installed clairmeta expects it to work, and this
        // path is already off the view body.
        guard let python = forceResolvePython() else { throw ValidatorError.notInstalled }
        let running = RunningProcess()
        return try await withTaskCancellationHandler {
          try await Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: python)
            p.arguments = interpreterFlags(for: python) + ["-c", script, packageURL.path]
            // Resolve the bundled asdcp tools BEFORE setting up the environment
            // so we can both inject them on PATH (when deep analysis is on) and
            // report whether they were actually found.
            let asdcpDir = bundledAsdcpDirectory()
            let deepRan = deepAnalysis && asdcpDir != nil
            var env = environment(for: python)
            if deepRan, let dir = asdcpDir {
                // Put the bundled asdcp-unwrap/asdcp-info on PATH so ClairMeta
                // can do deep subtitle-content inspection (otherwise it skips
                // it and warns).
                let existing = env["PATH"] ?? "/usr/bin:/bin:/usr/local/bin"
                env["PATH"] = dir + ":" + existing
            }
            // Import ClairMeta through a space-free path so its XML catalog
            // actually loads — without this the CPL and PKL schema checks fail
            // on every Mac. See `spaceFreeImportShim`. First on PYTHONPATH so
            // it shadows site-packages; the dependencies still come from there.
            if let shim = spaceFreeImportShim(python: python) {
                if let existing = env["PYTHONPATH"], !existing.isEmpty {
                    env["PYTHONPATH"] = shim + ":" + existing
                } else {
                    env["PYTHONPATH"] = shim
                }
            }
            // Silence ClairMeta's import-time "Missing dependency : asdcp-…"
            // warnings — they're misleading when we bundle the tools ourselves,
            // and the actual check findings come back through the report object
            // (not the logger). Keep stderr clean so the JSON marker is the only
            // thing on stdout/stderr that we have to find.
            env["CLAIRMETA_LOG_LEVEL"] = "ERROR"
            p.environment = env
            let out = Pipe()
            p.standardOutput = out
            if let progress {
                let err = Pipe()
                p.standardError = err
                let lines = ProgressLineBuffer()
                err.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty { handle.readabilityHandler = nil; return }
                    for line in lines.append(chunk) {
                        if let event = ClairMetaProgress(line: line) { progress(event) }
                    }
                }
            } else {
                p.standardError = FileHandle.nullDevice
            }
            try running.start(p)
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if running.wasCancelled { throw CancellationError() }
            let text = String(data: data, encoding: .utf8) ?? ""
            guard let marker = text.range(of: "CLAIRMETA_JSON_START") else {
                throw ValidatorError.failed(String(localized: "no output from ClairMeta"))
            }
            let jsonPart = text[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let jsonData = jsonPart.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw ValidatorError.failed(String(localized: "could not parse ClairMeta output"))
            }
            return report(fromClairMetaOutput: obj,
                          packageName: packageURL.lastPathComponent,
                          deepAnalysisRan: deepRan)
          }.value
        } onCancel: {
            running.cancel()
        }
    }
}

// MARK: - Progress

/// What ClairMeta is doing, as `DCPValidator.validate(progress:)` reports it.
public enum ClairMetaProgress: Sendable, Equatable {
    /// Reading the package's XML and probing its assets.
    case parsing
    /// Parsed: the package's size in bytes (what hashing will read) and files.
    case parsed(packageBytes: Int64, fileCount: Int)
    /// A family of checks starts (`"pkl"`, `"picture"`...), `index` of `count`.
    case module(name: String, index: Int, count: Int)
    /// Hashing one file: `done` of `size` bytes.
    case hashing(file: String, done: Int64, size: Int64)

    static let prefix = "CLAIRMETA_PROGRESS "

    /// One progress line of the script, or nil for anything else on stderr.
    public init?(line: String) {
        guard line.hasPrefix(Self.prefix),
              let data = line.dropFirst(Self.prefix.count).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["event"] as? String else { return nil }
        func int(_ key: String) -> Int64 { (object[key] as? NSNumber)?.int64Value ?? 0 }
        switch event {
        case "parsing":
            self = .parsing
        case "parsed":
            self = .parsed(packageBytes: int("bytes"), fileCount: Int(int("files")))
        case "module":
            self = .module(name: object["name"] as? String ?? "", index: Int(int("index")),
                           count: Int(int("count")))
        case "hash":
            self = .hashing(file: object["file"] as? String ?? "", done: int("done"), size: int("size"))
        default:
            return nil
        }
    }
}

/// Splits a byte stream into lines.
final class ProgressLineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    func append(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            if let text = String(data: line, encoding: .utf8) { lines.append(text) }
        }
        return lines
    }
}

/// A tool that a cancel from another thread can stop: the ClairMeta QC, and
/// DCPMediaExtractor's ffmpeg and asdcp-unwrap.
final class RunningProcess: @unchecked Sendable {
    private var process: Process?
    private var cancelled = false
    private let lock = NSLock()

    var wasCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    func start(_ p: Process) throws {
        lock.lock()
        if cancelled { lock.unlock(); throw CancellationError() }
        process = p
        lock.unlock()
        do { try p.run() } catch { finished(p); throw error }
        // A cancel that landed while run() was launching saw a process not
        // yet running and terminated nothing; the tool then ran to its end.
        if wasCancelled, p.isRunning { p.terminate() }
    }

    /// Lets go of `p` once it has exited. Kept, it would hold its pipes and
    /// its arguments (asdcp-unwrap's carry the content key) for as long as
    /// the owner lives.
    func finished(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        if process === p { process = nil }
    }

    var holdsProcess: Bool { lock.lock(); defer { lock.unlock() }; return process != nil }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }
}
