import Foundation
import AlphaSubCore

// MARK: - What a QC run found
//
// One list is the truth: the checks that ran, each with the messages it
// raised. The verdict, the counters, the findings shown in the app and every
// section of the exported report are read off that list and nothing else.
//
// It was not always so. The report used to carry three lists of findings, a
// table of checks and two totals, each filled separately — and a finding
// demoted from a warning to a note was demoted in one of them. The banner said
// WARNING, the line under it said "0 warning(s)", and two rows further down
// still read WARN. Numbers that are derived cannot disagree.

extension DCPValidator {

    /// How serious one message of a check is.
    public enum Level: String, Sendable, CaseIterable {
        /// The package breaks a rule; a server or a lab may reject it.
        case error
        /// Legal but suspicious, or against a recommendation.
        case warning
        /// For the record: a measurement, or something that could not be
        /// looked at. Never changes the verdict.
        case note
    }

    /// The families a report is organised in, in reading order: the container
    /// first, then what it holds, then who vouches for it.
    public enum Category: String, Sendable, CaseIterable {
        case package
        case packingList
        case composition
        case naming
        case picture
        case sound
        case timedText
        case immersiveAudio
        case signature
        case other

        public var title: String {
            switch self {
            case .package: return "Package structure"
            case .packingList: return "Packing list and file integrity"
            case .composition: return "Composition playlists"
            case .naming: return "Naming convention"
            case .picture: return "Picture"
            case .sound: return "Sound"
            case .timedText: return "Subtitles and captions"
            case .immersiveAudio: return "Immersive audio"
            case .signature: return "Signatures and certificates"
            case .other: return "Other checks"
            }
        }

        /// What the family verifies, in one line.
        public var scope: String {
            switch self {
            case .package:
                return "Folder contents, VOLINDEX and ASSETMAP: every file is listed, named and sized as the asset map says."
            case .packingList:
                return "PKL structure, and the size and hash of every asset it lists."
            case .composition:
                return "CPL structure, reels, durations and the track files each reel refers to."
            case .naming:
                return "The composition title against the ISDCF Digital Cinema Naming Convention and against what the package holds."
            case .picture:
                return "Picture track files: container size, frame rate, JPEG 2000 codestream, bit rate and MXF descriptors."
            case .sound:
                return "Sound track files: channel count and layout, sampling rate and bit depth."
            case .timedText:
                return "Subtitle and caption documents: structure, timing, positions, fonts and the glyphs the text needs."
            case .immersiveAudio:
                return "Immersive audio (IAB / Atmos) track files."
            case .signature:
                return "XML signatures of the CPLs and PKLs and the signer's certificate chain."
            case .other:
                return "Checks that belong to no other family."
            }
        }

        /// The family a ClairMeta check belongs to.
        ///
        /// - Parameters:
        ///   - module: the `dcp_check_<module>.py` that defines the check, as
        ///     ClairMeta's own settings key it. Authoritative when present.
        ///   - check: the check function's name, for a ClairMeta whose modules
        ///     could not be introspected.
        public static func forClairMeta(module: String, check: String) -> Category {
            switch module {
            case "global", "vol", "am": return .package
            case "pkl": return .packingList
            case "cpl": return .composition
            case "isdcf_dcnc": return .naming
            case "picture": return .picture
            case "sound": return .sound
            case "subtitle": return .timedText
            case "atmos": return .immersiveAudio
            case "sign": return .signature
            default: break
            }
            // Longest prefixes first: `check_assets_pkl_…` is a packing-list
            // check and must not be taken for a package one.
            let prefixes: [(String, Category)] = [
                ("check_dcnc", .naming),
                ("check_picture", .picture),
                ("check_sound", .sound),
                ("check_subtitle", .timedText),
                ("check_atmos", .immersiveAudio),
                ("check_assets_pkl", .packingList), ("check_pkl", .packingList),
                ("check_assets_cpl", .composition), ("check_cpl", .composition),
                ("check_assets_am", .package), ("check_am", .package),
                ("check_vol", .package), ("check_dcp", .package), ("check_link", .package),
                ("check_sign", .signature), ("check_document_signature", .signature),
            ]
            if check.contains("certif") { return .signature }
            return prefixes.first { check.hasPrefix($0.0) }?.1 ?? .other
        }
    }

    /// One check, run once against one thing.
    ///
    /// A check that applies to every composition runs once per composition and
    /// yields one of these each time; `CheckGroup` puts them back together.
    public struct CheckResult: Identifiable, Sendable {
        public enum Status: String, Sendable {
            case pass, note, warn, fail
            /// Did not apply to this package, so it says nothing about it.
            case skipped

            /// Worst first.
            var rank: Int {
                switch self {
                case .fail: return 0
                case .warn: return 1
                case .note: return 2
                case .pass: return 3
                case .skipped: return 4
                }
            }
        }

        /// Which engine ran the check.
        public enum Source: String, Sendable {
            case clairMeta = "ClairMeta"
            case native = "AlphaDCP"
        }

        public struct Message: Identifiable, Sendable {
            public let id = UUID()
            public var level: Level
            /// In the interface language, for the app.
            public var text: String
            /// In English, for the exported report.
            public var reportText: String
            /// Something the validator has to say about the message itself —
            /// that the checker which raised it is known to be wrong here.
            public var comment: Bilingual?

            public init(level: Level, text: String, reportText: String? = nil,
                        comment: Bilingual? = nil) {
                self.level = level
                self.text = text
                self.reportText = reportText ?? text
                self.comment = comment
            }
        }

        public let id = UUID()
        /// What the check verifies, as a sentence.
        public var name: String
        /// The engine's own name for it: `check_cpl_xml`, `ST428-7-FONT-COVERAGE`.
        public var identifier: String
        public var category: Category
        /// What this run looked at, outermost first: a CPL, then a track file
        /// in it. Empty for a check of the package as a whole.
        public var subject: [String]
        /// The clause a reader can look up.
        public var reference: String
        public var source: Source
        public var messages: [Message]
        public var skipped: Bool

        public init(name: String, identifier: String = "", category: Category = .other,
                    subject: [String] = [], reference: String = "",
                    source: Source = .clairMeta, messages: [Message] = [],
                    skipped: Bool = false) {
            self.name = name
            self.identifier = identifier
            self.category = category
            self.subject = subject
            self.reference = reference
            self.source = source
            self.messages = messages
            self.skipped = skipped
        }

        /// Read off the messages, never stored: a check whose only message was
        /// demoted to a note is a check with a note, everywhere at once.
        public var status: Status {
            if messages.contains(where: { $0.level == .error }) { return .fail }
            if messages.contains(where: { $0.level == .warning }) { return .warn }
            if !messages.isEmpty { return .note }
            return skipped ? .skipped : .pass
        }
    }

    /// One check and every run of it — the row a reader thinks of as "a check".
    public struct CheckGroup: Identifiable, Sendable {
        public var id: String { category.rawValue + "|" + key }
        let key: String
        public let category: Category
        public let name: String
        public let identifier: String
        public let reference: String
        public let source: CheckResult.Source
        public internal(set) var runs: [CheckResult]

        /// The worst any run came to.
        public var status: CheckResult.Status {
            runs.map(\.status).min { $0.rank < $1.rank } ?? .pass
        }
    }

    /// How many checks ended how. `passed + notes + warnings + failed`
    /// is `total`; the ones that did not apply are counted apart.
    public struct Tally: Sendable, Equatable {
        public var passed = 0
        public var notes = 0
        public var warnings = 0
        public var failed = 0
        public var skipped = 0

        public var total: Int { passed + notes + warnings + failed }

        mutating func count(_ status: CheckResult.Status) {
            switch status {
            case .pass: passed += 1
            case .note: notes += 1
            case .warn: warnings += 1
            case .fail: failed += 1
            case .skipped: skipped += 1
            }
        }
    }

    /// The report's one-word answer.
    public enum Verdict: String, Sendable {
        case passed, warning, failed
        /// The validator itself could not run; what follows is partial.
        case incomplete

        public var word: String {
            switch self {
            case .passed: return "PASSED"
            case .warning: return "PASSED WITH WARNINGS"
            case .failed: return "FAILED"
            case .incomplete: return "INCOMPLETE"
            }
        }
    }

    /// What was validated: the package, its compositions and its files.
    public struct PackageSummary: Sendable {
        public struct Composition: Sendable {
            public var title = ""
            public var id = ""
            public var fileName = ""
            public var kind = ""
            /// "OV" or "VF".
            public var type = ""
            public var issueDate = ""
            public var issuer = ""
            public var creator = ""
            public var durationFrames: Int?
            public var durationTimecode = ""
            public var editRate = ""
            public var frameRate = ""
            public var resolution = ""
            public var aspectRatio = ""
            public var stereoscopic = false
            public var highFrameRate = false
            public var encrypted = false
            public var signed = false
            public var reelCount = 0
            public var soundChannels: Int?
            public var soundConfiguration = ""
            public var soundLanguage = ""
            public var hasPicture = false
            public var hasSound = false
            public var hasSubtitles = false
            public var subtitleLanguage = ""
            public var hasOpenCaptions = false
            public var hasClosedCaptions = false
            public var hasAuxiliaryData = false
            public var hasMarkers = false

            public init() {}
        }

        public struct Asset: Sendable {
            public var path = ""
            public var id = ""
            /// "Picture", "Sound", "Subtitle", "CPL" … as the compositions use it.
            public var kind = ""
            public var mimeType = ""
            public var sizeBytes: Int64?
            /// The PKL hash recomputed and compared; nil when it was not.
            public var hashVerified: Bool?

            public init() {}
        }

        /// "SMPTE" or "Interop".
        public var standard = ""
        /// "OV" or "VF".
        public var packageType = ""
        public var sizeBytes: Int64?
        public var fileCount: Int?
        /// The external validator and its version, e.g. "ClairMeta 1.6.2".
        public var validator = ""
        public var compositions: [Composition] = []
        /// File names of the packing lists.
        public var packingLists: [String] = []
        public var assets: [Asset] = []

        public init() {}

        /// What to call the package's own documents where a check names them
        /// by file: a composition by its title, the packing list as such. The
        /// file names are UUIDs and tell a reader nothing.
        var documentLabels: [String: String] {
            var labels: [String: String] = [:]
            for composition in compositions where !composition.fileName.isEmpty && !composition.title.isEmpty {
                labels[composition.fileName] = "CPL " + composition.title
            }
            for name in packingLists where !name.isEmpty {
                // One packing list is "the PKL"; several have to be told apart.
                labels[name] = packingLists.count == 1 ? "PKL" : "PKL " + name
            }
            return labels
        }
    }

    public struct Report: Sendable {
        public var packageName: String
        /// Every check that ran, in the order it ran. The only stored result.
        public var checks: [CheckResult]
        /// A message about the tooling rather than the package.
        public var toolError: String?
        /// The validator could not run at all, so nothing here is a verdict.
        public var toolFailed: Bool
        /// Whether the deep asdcp-driven subtitle-content inspection ran.
        /// False when the user turned "Deep analysis" off, or when the bundled
        /// tools could not be located.
        public var deepAnalysisRan: Bool
        public var package: PackageSummary?

        public init(packageName: String = "", checks: [CheckResult] = [],
                    toolError: String? = nil, toolFailed: Bool = false,
                    deepAnalysisRan: Bool = false, package: PackageSummary? = nil) {
            self.packageName = packageName
            self.checks = checks
            self.toolError = toolError
            self.toolFailed = toolFailed
            self.deepAnalysisRan = deepAnalysisRan
            self.package = package
        }

        // MARK: Derived — the app's lists

        private func findings(_ level: Level) -> [Finding] {
            checks.flatMap { check in
                check.messages.filter { $0.level == level }.map { message in
                    Finding(check: check.name,
                            message: [message.comment?.localized, message.text]
                                .compactMap { $0 }.joined(separator: " — "))
                }
            }
        }

        public var errors: [Finding] { findings(.error) }
        public var warnings: [Finding] { findings(.warning) }
        public var info: [Finding] { findings(.note) }

        /// No error, and a validator that actually ran.
        public var valid: Bool {
            !toolFailed && !checks.contains { $0.status == .fail }
        }

        // MARK: Derived — the report's rows and numbers

        /// The checks, one row each, family by family in reading order. Within
        /// a family the rows that need reading come first; the rest keep the
        /// order they ran in.
        public var groups: [CheckGroup] {
            var order: [String] = []
            var byID: [String: CheckGroup] = [:]
            for check in checks {
                let key = check.identifier.isEmpty ? check.name : check.identifier
                let id = check.category.rawValue + "|" + key
                if byID[id] == nil {
                    order.append(id)
                    byID[id] = CheckGroup(key: key, category: check.category, name: check.name,
                                          identifier: check.identifier, reference: check.reference,
                                          source: check.source, runs: [])
                }
                byID[id]?.runs.append(check)
            }
            let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            let categoryIndex = Dictionary(uniqueKeysWithValues:
                Category.allCases.enumerated().map { ($1, $0) })
            return order.compactMap { byID[$0] }.sorted { a, b in
                if a.category != b.category {
                    return (categoryIndex[a.category] ?? 0) < (categoryIndex[b.category] ?? 0)
                }
                // Problems and notes first, then what passed, then what did
                // not apply — each in running order.
                let ra = Self.readingRank(a.status), rb = Self.readingRank(b.status)
                if ra != rb { return ra < rb }
                return (position[a.id] ?? 0) < (position[b.id] ?? 0)
            }
        }

        private static func readingRank(_ status: CheckResult.Status) -> Int {
            switch status {
            case .fail: return 0
            case .warn: return 1
            case .note: return 2
            case .pass: return 3
            case .skipped: return 4
            }
        }

        public var tally: Tally { Self.tally(of: groups) }

        static func tally(of groups: [CheckGroup]) -> Tally {
            var tally = Tally()
            for group in groups { tally.count(group.status) }
            return tally
        }

        /// Checks that ran, and the ones that passed outright.
        public var totalChecks: Int { tally.total }
        public var passedChecks: Int { tally.passed }

        /// Failed on an error, a warning on a warning, passed otherwise. Notes
        /// are for the record and do not colour the verdict — a measurement is
        /// not a reservation.
        public var verdict: Verdict {
            if toolFailed { return .incomplete }
            let tally = self.tally
            if tally.failed > 0 { return .failed }
            if tally.warnings > 0 { return .warning }
            return .passed
        }

        public var summary: String {
            if let toolError { return toolError }
            let errors = self.errors
            if !errors.isEmpty { return String(localized: "QC found \(errors.count) error(s).") }
            let warnings = self.warnings
            if !warnings.isEmpty { return String(localized: "QC passed with \(warnings.count) warning(s).") }
            return info.isEmpty
                ? String(localized: "QC passed — DCP is valid.")
                : String(localized: "QC passed with notes.")
        }

        /// One-line label describing whether the deep asdcp-driven subtitle
        /// inspection ran. Surfaced in the QC UI so the user understands why
        /// the check count is lower when it's off.
        public var deepAnalysisLabel: String {
            deepAnalysisRan
                ? String(localized: "Deep subtitle-content inspection ran (asdcp tools)")
                : String(localized: "Deep subtitle-content inspection skipped")
        }
    }
}

// MARK: - Reading ClairMeta's answer

extension DCPValidator {

    /// The clauses a ClairMeta check cites, from its docstring.
    ///
    /// The docstrings end in a `References:` block, one source per line. Links
    /// are dropped — a report is read on paper as often as on a screen — and
    /// so is the "N/A" ClairMeta writes when a check follows no standard.
    static func references(inDocstring doc: String) -> String {
        guard let marker = doc.range(of: "References:") ?? doc.range(of: "Reference:") else { return "" }
        var seen = Set<String>()
        return doc[marker.upperBound...]
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "N/A" && !$0.lowercased().hasPrefix("http") }
            .filter { seen.insert($0).inserted }
            .joined(separator: "; ")
    }

    /// What a check's `asset_stack` says it looked at, in words a reader can
    /// place: a composition by its title rather than by a UUID file name, a
    /// track file by its name rather than by its path.
    static func subject(forStack stack: [String], labels: [String: String]) -> [String] {
        stack.compactMap { element in
            // The package itself, which the script sends as "".
            guard !element.isEmpty else { return nil }
            if let label = labels[element] { return label }
            return (element as NSString).lastPathComponent
        }
    }

    /// Builds the report from the JSON the ClairMeta script prints.
    ///
    /// Pure, so the two adjustments it makes — a missing asdcp tool is a gap in
    /// the tooling rather than a defect in the package, and ClairMeta's
    /// multi-CPL annotation finding is its own defect — are made once, on the
    /// checks themselves, and are testable without a Python interpreter.
    static func report(fromClairMetaOutput obj: [String: Any], packageName: String,
                       deepAnalysisRan: Bool) -> Report {
        let package = packageSummary(obj["package"] as? [String: Any])
        let labels = package?.documentLabels ?? [:]
        let cplCount = obj["cplCount"] as? Int ?? package?.compositions.count ?? 0

        // ClairMeta 1.6.2 cannot pass a multi-CPL package, however it is
        // built. `dcp_check_cpl.py` asks a multi-CPL PKL to carry the *common
        // denominator* of the CPL titles as its AnnotationText — then falls
        // through an `elif` that re-tests the same field for EQUALITY without
        // re-testing `is_multi_cpl`. Satisfying the first rule therefore trips
        // the second, once per CPL, and no single annotation can equal four
        // different titles. Omitting the field is not a way out either:
        // easyDCP fails the package outright.
        //
        // Demoted, not deleted — and only when ClairMeta's own multi-CPL rule
        // is demonstrably met (the CPL title starts with the annotation). A
        // package whose annotation is genuinely unrelated still warns.
        let falsePositive = Bilingual("Known ClairMeta defect, not a fault in this package: a multi-CPL DCP cannot satisfy this check. ClairMeta asks for the common denominator of the CPL titles as the PKL AnnotationText, then re-tests that same value for equality against each title — which no single annotation can meet. easyDCP passes the same package.")

        var toolGap = false
        let checks: [CheckResult] = (obj["checks"] as? [[String: Any]] ?? []).map { entry in
            let identifier = entry["id"] as? String ?? ""
            var messages: [CheckResult.Message] = []
            for raw in entry["messages"] as? [[String: Any]] ?? [] {
                let text = raw["message"] as? String ?? ""
                // ClairMeta needs the external asdcp-unwrap / asdcp-info tools
                // to inspect UNENCRYPTED subtitle MXFs. Their absence is a gap
                // in the QC tooling, not a defect of the DCP — taken out of the
                // findings whatever severity ClairMeta gave it, and reported
                // once as such. Its own wording is "asdcp-info not available";
                // matching bare "asdcp" was far too wide: every InterOp schema
                // error names the namespace …/PROTO-ASDCP-CPL-20040511#.
                if isMissingToolMessage(text) { toolGap = true; continue }
                let level: Level
                switch (raw["level"] as? String ?? "error").lowercased() {
                case "error": level = .error
                case "warning": level = .warning
                case "info": level = .note
                // "silent" is ClairMeta's own word for a finding its profile
                // suppresses; its report leaves those out and so does this.
                default: continue
                }
                if level == .warning, cplCount > 1, isMultiCPLAnnotationFalsePositive(text) {
                    messages.append(.init(level: .note, text: text, comment: falsePositive))
                } else {
                    messages.append(.init(level: level, text: text))
                }
            }
            var name = entry["check"] as? String ?? identifier
            // ClairMeta ends some descriptions with a full stop and not
            // others; a column of them reads better without.
            if name.hasSuffix("."), !name.hasSuffix("..") { name.removeLast() }
            return CheckResult(
                name: name,
                identifier: identifier,
                category: .forClairMeta(module: entry["module"] as? String ?? "", check: identifier),
                subject: subject(forStack: entry["stack"] as? [String] ?? [], labels: labels),
                reference: references(inDocstring: entry["doc"] as? String ?? ""),
                source: .clairMeta,
                messages: messages,
                skipped: entry["bypass"] as? Bool ?? false)
        }

        var toolError = obj["toolError"] as? String
        let toolFailed = toolError != nil
        if toolGap && toolError == nil {
            toolError = String(localized: "Deep subtitle-content inspection was skipped (ClairMeta needs the asdcp-unwrap tool). All other checks ran.")
        }
        return Report(packageName: packageName, checks: checks, toolError: toolError,
                      toolFailed: toolFailed, deepAnalysisRan: deepAnalysisRan,
                      package: package)
    }

    /// A value ClairMeta parsed, as text — or nil for the blanks it fills in
    /// with "Unknown" when a field is absent from the package.
    private static func text(_ value: Any?) -> String {
        switch value {
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            return trimmed == "Unknown" ? "" : trimmed
        case let number as NSNumber:
            // 24 rather than 24.0, 23.976 as it is.
            let double = number.doubleValue
            if double == double.rounded(), abs(double) < 1e15 { return String(Int64(double)) }
            return String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), double)
        default:
            return ""
        }
    }

    private static func integer(_ value: Any?) -> Int64? {
        switch value {
        case let number as NSNumber: return number.int64Value
        case let string as String: return Int64(string)
        default: return nil
        }
    }

    static func packageSummary(_ obj: [String: Any]?) -> PackageSummary? {
        guard let obj else { return nil }
        var summary = PackageSummary()
        summary.standard = text(obj["schema"])
        summary.packageType = text(obj["type"])
        summary.sizeBytes = integer(obj["size"])
        summary.fileCount = integer(obj["files"]).map(Int.init)
        summary.validator = text(obj["validator"])
        summary.compositions = (obj["cpls"] as? [[String: Any]] ?? []).map { cpl in
            var c = PackageSummary.Composition()
            c.title = text(cpl["ContentTitleText"])
            c.id = text(cpl["Id"])
            c.fileName = text(cpl["FileName"])
            c.kind = text(cpl["ContentKind"])
            c.type = text(cpl["Type"])
            c.issueDate = text(cpl["IssueDate"])
            c.issuer = text(cpl["Issuer"])
            c.creator = text(cpl["Creator"])
            c.durationFrames = integer(cpl["TotalDuration"]).map(Int.init)
            c.durationTimecode = text(cpl["TotalTimeCodeDuration"])
            c.editRate = text(cpl["EditRate"])
            c.frameRate = text(cpl["FrameRate"])
            c.resolution = text(cpl["Resolution"])
            c.aspectRatio = text(cpl["ScreenAspectRatio"])
            c.stereoscopic = cpl["Stereoscopic"] as? Bool ?? false
            c.highFrameRate = cpl["HighFrameRate"] as? Bool ?? false
            c.encrypted = cpl["Encrypted"] as? Bool ?? false
            c.signed = cpl["Signed"] as? Bool ?? false
            c.reelCount = integer(cpl["Reels"]).map(Int.init) ?? 0
            c.soundChannels = integer(cpl["ChannelCount"]).map(Int.init)
            c.soundConfiguration = text(cpl["ChannelConfiguration"])
            c.soundLanguage = text(cpl["SoundLanguage"])
            c.hasPicture = cpl["Picture"] as? Bool ?? false
            c.hasSound = cpl["Sound"] as? Bool ?? false
            c.hasSubtitles = cpl["Subtitle"] as? Bool ?? false
            c.subtitleLanguage = text(cpl["SubtitleLanguage"])
            c.hasOpenCaptions = cpl["OpenCaption"] as? Bool ?? false
            c.hasClosedCaptions = cpl["ClosedCaption"] as? Bool ?? false
            c.hasAuxiliaryData = cpl["AuxData"] as? Bool ?? false
            c.hasMarkers = cpl["Markers"] as? Bool ?? false
            return c
        }
        summary.packingLists = obj["pkls"] as? [String] ?? []
        summary.assets = (obj["assets"] as? [[String: Any]] ?? []).map { asset in
            var a = PackageSummary.Asset()
            a.path = text(asset["path"])
            a.id = text(asset["id"])
            a.kind = text(asset["kind"])
            a.mimeType = text(asset["type"])
            a.sizeBytes = integer(asset["size"])
            a.hashVerified = asset["hash"] as? Bool
            return a
        }
        return summary
    }
}
