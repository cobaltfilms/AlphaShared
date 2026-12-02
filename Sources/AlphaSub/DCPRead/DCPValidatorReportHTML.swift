import Foundation

// MARK: - The exported QC report
//
// A document, not a dump. It is what a lab receives with a delivery, and it
// has to answer in the order the questions come: is the package good; what was
// validated; what, if anything, was found; and — for whoever wants to check —
// every check that ran, under the family it belongs to.
//
// The families are the answer to "there are 470 lines and no way in". ClairMeta
// runs each check once per composition, per track file, per certificate, so one
// flat alphabetical table repeated every line two to nine times and sorted a
// signature check next to a subtitle one. A check is a row here, the things it
// ran on are inside the row, and the rows sit under Package, Packing list,
// Composition, Naming, Picture, Sound, Subtitles, Signatures — the way an
// easyDCP report is read.
//
// English throughout, whatever language the app runs in: the document travels.

extension DCPValidator.Report {

    /// A self-contained HTML report suitable for delivery: no external
    /// resources, readable without scripts, printable.
    ///
    /// - Parameters:
    ///   - generatedAt: the moment the validation finished.
    ///   - application: the app that ran it, e.g. "AlphaDCP 1.4.2". Defaults to
    ///     the running app's name and version.
    public func htmlReport(generatedAt: Date = Date(), application: String? = nil) -> String {
        ReportHTML(report: self, generatedAt: generatedAt,
                   application: application ?? ReportHTML.runningApplication()).render()
    }
}

struct ReportHTML {
    typealias Status = DCPValidator.CheckResult.Status
    typealias Group = DCPValidator.CheckGroup
    typealias Category = DCPValidator.Category

    let report: DCPValidator.Report
    let generatedAt: Date
    /// "AlphaDCP 1.4.2", or empty.
    let application: String

    static func runningApplication() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleName"] as? String ?? ""
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        return [name, version].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Text helpers

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func esc(_ s: String) -> String { Self.esc(s) }

    /// "1 check", "3 checks".
    static func count(_ n: Int, _ noun: String) -> String {
        n == 1 ? "1 \(noun)" : "\(n) \(noun)s"
    }

    /// Decimal units, with a point: the report is in English whatever the
    /// machine's locale, and "15,91 Go" is not.
    static func bytes(_ value: Int64) -> String {
        let units = ["bytes", "kB", "MB", "GB", "TB"]
        var amount = Double(value)
        var unit = 0
        while amount >= 1000, unit < units.count - 1 {
            amount /= 1000
            unit += 1
        }
        if unit == 0 { return value == 1 ? "1 byte" : "\(value) bytes" }
        let digits = amount >= 100 ? 0 : (amount >= 10 ? 1 : 2)
        return String(format: "%.\(digits)f %@", locale: Locale(identifier: "en_US_POSIX"),
                      amount, units[unit])
    }

    private var timestamp: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMMM yyyy, HH:mm zzz"
        return formatter.string(from: generatedAt)
    }

    /// How many lines one check may take: of findings, and of things it ran on
    /// without a word.
    static let lineLimit = 200
    static let quietRunLimit = 40

    static func label(_ status: Status) -> (word: String, cls: String) {
        switch status {
        case .pass: return ("Pass", "pass")
        case .note: return ("Note", "note")
        case .warn: return ("Warning", "warn")
        case .fail: return ("Error", "fail")
        case .skipped: return ("N/A", "na")
        }
    }

    private func pill(_ status: Status) -> String {
        let (word, cls) = Self.label(status)
        return "<span class=\"pill p-\(cls)\">\(word)</span>"
    }

    private func pill(_ level: DCPValidator.Level) -> String {
        switch level {
        case .error: return pill(Status.fail)
        case .warning: return pill(Status.warn)
        case .note: return pill(Status.note)
        }
    }

    /// The one sentence under the verdict. Counts checks, as the tiles below
    /// it do — the same unit everywhere, so no two numbers can seem to differ.
    static func lead(_ verdict: DCPValidator.Verdict, _ tally: DCPValidator.Tally) -> String {
        switch verdict {
        case .incomplete:
            return "The validator could not run, so this is not a verdict on the package. Only the checks listed below were made."
        case .failed:
            var sentence = "\(tally.failed) of \(count(tally.total, "check")) failed"
            if tally.warnings > 0 { sentence += ", and \(tally.warnings) raised a warning" }
            return sentence + "."
        case .warning:
            return "No errors. \(tally.warnings) of \(count(tally.total, "check")) raised a warning."
        case .passed:
            var sentence = tally.total == 1 ? "The one check that ran passed" : "All \(tally.total) checks passed"
            if tally.notes == 1 {
                sentence += ", one of them with a note for the record"
            } else if tally.notes > 1 {
                sentence += ", \(tally.notes) of them with a note for the record"
            }
            return sentence + "."
        }
    }

    private func subjectText(_ run: DCPValidator.CheckResult) -> String {
        run.subject.isEmpty ? "" : run.subject.joined(separator: " › ")
    }

    /// The leading part of the subject that every run of a check shares, when
    /// there is more than one run and each still has something of its own
    /// after it.
    static func sharedContext(of runs: [DCPValidator.CheckResult]) -> [String] {
        guard runs.count > 1, let first = runs.first?.subject else { return [] }
        var shared = Array(first.dropLast())
        for run in runs.dropFirst() {
            let own = Array(run.subject.dropLast())
            shared = Array(zip(shared, own).prefix { $0 == $1 }.map(\.0))
            if shared.isEmpty { break }
        }
        return shared
    }

    // MARK: Sections

    private func masthead() -> String {
        let name = application.split(separator: " ").first.map(String.init) ?? ""
        let brand = name.isEmpty
            ? "<div class=\"brand\">DCP Validation Report</div>"
            : "<div class=\"brand\">\(esc(name))<span>DCP Validation Report</span></div>"
        return """
        <header class="masthead">\(brand)<div class="stamp">\(esc(timestamp))</div></header>
        """
    }

    private func verdictBlock(_ verdict: DCPValidator.Verdict, _ tally: DCPValidator.Tally) -> String {
        let (cls, mark): (String, String) = {
            switch verdict {
            case .passed: return ("v-pass", "✓")
            case .warning: return ("v-warn", "!")
            case .failed: return ("v-fail", "✕")
            case .incomplete: return ("v-inc", "?")
            }
        }()
        let tool = report.toolError.map { "<p class=\"tool\">\(esc($0))</p>" } ?? ""
        return """
        <section class="verdict \(cls)">
          <div class="seal" aria-hidden="true">\(mark)</div>
          <div>
            <div class="v-word">\(verdict.word)</div>
            <h1 class="v-pkg">\(esc(report.packageName))</h1>
            <p class="v-lead">\(esc(Self.lead(verdict, tally)))</p>\(tool)
          </div>
        </section>
        """
    }

    private func facts() -> String {
        var items: [(String, String)] = []
        if let package = report.package {
            if !package.standard.isEmpty { items.append(("Standard", package.standard)) }
            switch package.packageType {
            case "OV": items.append(("Package type", "Original version (OV)"))
            case "VF": items.append(("Package type", "Version file (VF)"))
            case let other where !other.isEmpty: items.append(("Package type", other))
            default: break
            }
            if let size = package.sizeBytes { items.append(("Size", Self.bytes(size))) }
            if let files = package.fileCount { items.append(("Files", "\(files)")) }
            if !package.compositions.isEmpty {
                items.append(("Compositions", "\(package.compositions.count)"))
                let encrypted = package.compositions.filter(\.encrypted).count
                items.append(("Encryption", encrypted == 0 ? "Not encrypted"
                              : (encrypted == package.compositions.count ? "Encrypted" : "Partly encrypted")))
                let signed = package.compositions.filter(\.signed).count
                items.append(("Signature", signed == 0 ? "Not signed"
                              : (signed == package.compositions.count ? "Signed" : "Partly signed")))
            }
        }
        items.append(("Deep analysis", report.deepAnalysisRan ? "Yes" : "No"))
        let engines = [application, report.package?.validator ?? ""].filter { !$0.isEmpty }
        if !engines.isEmpty { items.append(("Validated with", engines.joined(separator: " · "))) }
        let cells = items.map { "<div><dt>\(esc($0.0))</dt><dd>\(esc($0.1))</dd></div>" }.joined()
        return "<dl class=\"facts\">\(cells)</dl>"
    }

    private func tiles(_ tally: DCPValidator.Tally) -> String {
        func tile(_ n: Int, _ label: String, _ cls: String, sub: String = "") -> String {
            let tone = (cls.isEmpty || n == 0) ? "" : " t-\(cls)"
            let dim = (n == 0 && !cls.isEmpty) ? " zero" : ""
            return "<div class=\"tile\(tone)\(dim)\"><b>\(n)</b><span>\(label)</span>\(sub)</div>"
        }
        let skipped = tally.skipped > 0
            ? "<small>\(Self.count(tally.skipped, "more check")) did not apply</small>" : ""
        return """
        <section class="tiles">
        \(tile(tally.total, "Checks", "", sub: skipped))\
        \(tile(tally.passed, "Passed", "pass"))\
        \(tile(tally.notes, "Notes", "note"))\
        \(tile(tally.warnings, "Warnings", "warn"))\
        \(tile(tally.failed, "Errors", "fail"))
        </section>
        """
    }

    /// What a family came to, for its line in the summary: the worst of its
    /// checks. A note does not colour it, as it does not colour the verdict —
    /// the notes have a column and a count of their own.
    private static func status(of groups: [Group]) -> Status {
        let ran = groups.map(\.status).filter { $0 != .skipped }
        guard let worst = ran.min(by: { $0.rank < $1.rank }) else { return .skipped }
        return worst == .note ? .pass : worst
    }

    private func categoryTable(_ byCategory: [(Category, [Group])],
                               _ total: DCPValidator.Tally) -> String {
        func cell(_ n: Int) -> String {
            "<td class=\"num\(n == 0 ? " zero" : "")\">\(n)</td>"
        }
        let rows = byCategory.map { category, groups -> String in
            let tally = DCPValidator.Report.tally(of: groups)
            return """
            <tr><td><a href="#cat-\(category.rawValue)">\(esc(category.title))</a></td>\
            \(cell(tally.total))\(cell(tally.passed))\(cell(tally.notes))\(cell(tally.warnings))\(cell(tally.failed))\
            <td class="res">\(pill(Self.status(of: groups)))</td></tr>
            """
        }.joined(separator: "\n")
        return """
        <h2>Summary by category</h2>
        <div class="card"><table class="cats">
        <thead><tr><th>Category</th><th class="num">Checks</th><th class="num">Passed</th>\
        <th class="num">Notes</th><th class="num">Warnings</th><th class="num">Errors</th><th class="res">Result</th></tr></thead>
        <tbody>
        \(rows)
        </tbody>
        <tfoot><tr><td>All categories</td>\(cell(total.total))\(cell(total.passed))\(cell(total.notes))\
        \(cell(total.warnings))\(cell(total.failed))<td class="res"></td></tr></tfoot>
        </table></div>
        """
    }

    private func finding(_ group: Group) -> String {
        let (_, cls) = Self.label(group.status)
        let runs = group.runs.filter { !$0.messages.isEmpty }
        var seen = Set<String>()
        let comments = runs.flatMap(\.messages).compactMap { $0.comment?.english }
            .filter { seen.insert($0).inserted }
            .map { "<p class=\"f-comment\">\(esc($0))</p>" }.joined()
        // A level on each line only when the check raised more than one kind.
        let mixed = Set(runs.flatMap(\.messages).map(\.level)).count > 1
        let all = runs.flatMap { run in
            run.messages.map { message -> String in
                let subject = subjectText(run)
                let where_ = subject.isEmpty ? "" : "<div class=\"subj\">\(esc(subject))</div>"
                let level = mixed ? pill(message.level) + " " : ""
                return "<li>\(where_)<div class=\"msg\">\(level)\(esc(message.reportText))</div></li>"
            }
        }
        // A check that fails on three thousand image subtitles does not need
        // three thousand lines to say so; the count says the rest.
        let lines = all.prefix(Self.lineLimit).joined()
            + (all.count > Self.lineLimit
               ? "<li class=\"rest\">… and \(all.count - Self.lineLimit) more of the same check, not listed.</li>" : "")
        let foot = [group.identifier, group.reference, group.source.rawValue]
            .filter { !$0.isEmpty }.map(esc).joined(separator: " · ")
        return """
        <article class="finding f-\(cls)">
          <div class="f-head">\(pill(group.status))<span class="f-name">\(esc(group.name))</span>\
        <a class="f-cat" href="#cat-\(group.category.rawValue)">\(esc(group.category.title))</a></div>
          \(comments)<ul class="f-rows">\(lines)</ul>
          <div class="f-foot">\(foot)</div>
        </article>
        """
    }

    private func findings(_ groups: [Group]) -> String {
        let sections: [(Status, String)] = [(.fail, "Errors"), (.warn, "Warnings"), (.note, "Notes")]
        let body = sections.compactMap { status, title -> String? in
            let matching = groups.filter { $0.status == status }
            guard !matching.isEmpty else { return nil }
            return "<h3>\(title)<span class=\"n\">\(matching.count)</span></h3>"
                + matching.map(finding).joined()
        }.joined()
        guard !body.isEmpty else {
            // With no check at all there is nothing to be reassuring about.
            guard !groups.isEmpty else { return "" }
            return "<h2>Findings</h2><p class=\"none\">Nothing to report: no check raised an error, a warning or a note.</p>"
        }
        return "<h2>Findings</h2>" + body
    }

    private func compositions() -> String {
        guard let package = report.package, !package.compositions.isEmpty else { return "" }
        let cards = package.compositions.map { c -> String in
            var items: [(String, String)] = []
            if !c.kind.isEmpty { items.append(("Content kind", c.kind)) }
            if !c.durationTimecode.isEmpty || c.durationFrames != nil {
                var duration = c.durationTimecode
                if let frames = c.durationFrames {
                    let detail = c.editRate.isEmpty ? Self.count(frames, "frame")
                        : "\(Self.count(frames, "frame")) at \(c.editRate) fps"
                    duration += duration.isEmpty ? detail : " (\(detail))"
                }
                items.append(("Duration", duration))
            }
            if c.reelCount > 0 { items.append(("Reels", "\(c.reelCount)")) }
            if c.hasPicture || !c.resolution.isEmpty {
                var picture: [String] = []
                if !c.resolution.isEmpty { picture.append(c.resolution.replacingOccurrences(of: "x", with: " × ")) }
                if !c.aspectRatio.isEmpty { picture.append("\(c.aspectRatio):1") }
                if !c.frameRate.isEmpty { picture.append("\(c.frameRate) fps\(c.highFrameRate ? " (HFR)" : "")") }
                picture.append(c.stereoscopic ? "3D" : "2D")
                items.append(("Picture", picture.joined(separator: " · ")))
            }
            if c.hasSound || c.soundChannels != nil {
                var sound: [String] = []
                if let channels = c.soundChannels { sound.append(Self.count(channels, "channel")) }
                if !c.soundConfiguration.isEmpty { sound.append(c.soundConfiguration) }
                if !c.soundLanguage.isEmpty { sound.append(c.soundLanguage) }
                items.append(("Sound", sound.isEmpty ? "Present" : sound.joined(separator: " · ")))
            }
            var text: [String] = []
            if c.hasSubtitles { text.append(c.subtitleLanguage.isEmpty ? "Subtitles" : "Subtitles (\(c.subtitleLanguage))") }
            if c.hasOpenCaptions { text.append("Open captions") }
            if c.hasClosedCaptions { text.append("Closed captions") }
            items.append(("Subtitles and captions", text.isEmpty ? "None" : text.joined(separator: " · ")))
            var extras: [String] = []
            if c.hasAuxiliaryData { extras.append("Auxiliary data") }
            if c.hasMarkers { extras.append("Markers") }
            if !extras.isEmpty { items.append(("Also carries", extras.joined(separator: " · "))) }
            items.append(("Security", [c.encrypted ? "Encrypted" : "Not encrypted",
                                       c.signed ? "Signed" : "Not signed"].joined(separator: " · ")))
            if !c.issueDate.isEmpty { items.append(("Issue date", c.issueDate)) }
            if !c.issuer.isEmpty { items.append(("Issuer", c.issuer)) }
            if !c.creator.isEmpty { items.append(("Creator", c.creator)) }
            if !c.id.isEmpty { items.append(("UUID", c.id)) }
            let cells = items.map { label, value -> String in
                let wide = label == "UUID" ? " class=\"wide\"" : ""
                return "<div\(wide)><dt>\(esc(label))</dt><dd>\(esc(value))</dd></div>"
            }.joined()
            let type = c.type.isEmpty ? "" : "<span class=\"pill p-na\">\(esc(c.type))</span>"
            return """
            <article class="cpl"><div class="cpl-title"><span>\(esc(c.title.isEmpty ? c.fileName : c.title))</span>\(type)</div>
            <dl>\(cells)</dl></article>
            """
        }.joined(separator: "\n")
        return "<h2>Compositions<small>\(Self.count(package.compositions.count, "playlist")) in this package</small></h2>\n" + cards
    }

    private func row(_ group: Group) -> String {
        let status = group.status
        let (_, cls) = Self.label(status)
        let withMessages = group.runs.contains { !$0.messages.isEmpty }
        // Said once for the check, not once per thing it ran on.
        var seen = Set<String>()
        let comments = group.runs.flatMap(\.messages).compactMap { $0.comment?.english }
            .filter { seen.insert($0).inserted }
            .map { "<div class=\"cmt\">\(esc($0))</div>" }.joined()
        // What every run has in common — the packing list each asset was
        // hashed against — is said once above the list, not on every line.
        let shared = Self.sharedContext(of: group.runs)
        let within = shared.isEmpty ? ""
            : "<div class=\"within\">In <span class=\"subj\">\(esc(shared.joined(separator: " › ")))</span></div>"
        // Everything that raised something, then the first of what passed:
        // a package of image subtitles runs each asset check thousands of
        // times, and a page listing them all is megabytes of "passed".
        let raised = group.runs.filter { !$0.messages.isEmpty }.prefix(Self.lineLimit)
        let quiet = group.runs.filter { $0.messages.isEmpty }
        let listed = Array(raised) + Array(quiet.prefix(Self.quietRunLimit))
        let unlisted = group.runs.count - listed.count
        let runs = listed.map { run -> String in
            let (_, runClass) = Self.label(run.status)
            let subject = run.subject.dropFirst(shared.count).joined(separator: " › ")
            let messages = run.messages.map { "<div class=\"msg\">\(esc($0.reportText))</div>" }.joined()
            let what = subject.isEmpty
                ? (messages.isEmpty ? "<span class=\"subj\">The package as a whole</span>" : "")
                : "<span class=\"subj\">\(esc(subject))</span>"
            return "<li class=\"r-\(runClass)\"><i></i><div>\(what)\(messages)</div></li>"
        }.joined() + (unlisted > 0 ? "<li class=\"rest\">… and \(unlisted) more, not listed.</li>" : "")
        let meta = [group.identifier.isEmpty ? "" : "<code>\(esc(group.identifier))</code>",
                    esc(group.source.rawValue)].filter { !$0.isEmpty }.joined(separator: " · ")
        let applies: String = {
            if status == .skipped { return "Not applicable" }
            if group.runs.count == 1 { return group.runs[0].subject.last ?? "Package" }
            return Self.count(group.runs.count, "item")
        }()
        return """
        <tr data-st="\(cls)"><td class="st">\(pill(status))</td>\
        <td class="ck"><details\(withMessages ? " open" : "")><summary>\(esc(group.name))</summary>\
        <div class="more"><div class="meta">\(meta)</div>\(comments)\(within)<ul class="runs">\(runs)</ul></div></details></td>\
        <td class="ap" title="\(esc(applies))">\(esc(applies))</td>\
        <td class="rf">\(esc(group.reference))</td></tr>
        """
    }

    private func checks(_ byCategory: [(Category, [Group])]) -> String {
        guard !byCategory.isEmpty else { return "" }
        let sections = byCategory.map { category, groups -> String in
            let tally = DCPValidator.Report.tally(of: groups)
            let status = Self.status(of: groups)
            var parts: [String] = []
            if tally.failed > 0 { parts.append(Self.count(tally.failed, "error")) }
            if tally.warnings > 0 { parts.append(Self.count(tally.warnings, "warning")) }
            if tally.notes > 0 { parts.append(Self.count(tally.notes, "note")) }
            let outcome = parts.isEmpty ? (tally.total == 0 ? "not applicable" : "all passed")
                                        : parts.joined(separator: ", ")
            let counted = tally.total == 0 ? Self.count(tally.skipped, "check")
                                           : Self.count(tally.total, "check")
            // Open where something needs reading — an error or a warning. A
            // note is quoted in full under Findings already, and every package
            // raises one (the measured bit rate): opening on notes would leave
            // Picture open on every report.
            let open = tally.failed + tally.warnings > 0
            return """
            <details class="cat" id="cat-\(category.rawValue)"\(open ? " open" : "")>
            <summary><span class="cat-title">\(esc(category.title))</span>\
            <span class="cat-count">\(counted) · \(outcome)</span>\(pill(status))</summary>
            <p class="cat-scope">\(esc(category.scope))</p>
            <table class="checks"><thead><tr><th>Result</th><th>Check</th><th>Applies to</th><th class="rf">Reference</th></tr></thead>
            <tbody>
            \(groups.map(row).joined(separator: "\n"))
            </tbody></table>
            </details>
            """
        }.joined(separator: "\n")
        return """
        <h2>Checks by category<small>select a check to see what it was run on</small></h2>
        <div class="toolbar">
          <input id="q" type="search" placeholder="Filter checks…" aria-label="Filter checks">
          <label><input id="only" type="checkbox"> Only checks with findings</label>
          <button type="button" id="openall">Expand all</button>
          <button type="button" id="closeall">Collapse all</button>
        </div>
        \(sections)
        """
    }

    private static func kind(of asset: DCPValidator.PackageSummary.Asset) -> String {
        switch asset.kind {
        case "CPL": return "Composition playlist"
        case "Picture": return "Picture track file"
        case "Sound": return "Sound track file"
        case "Subtitle": return "Subtitles"
        case "OpenCaption": return "Open captions"
        case "ClosedCaption": return "Closed captions"
        case "AuxData": return "Auxiliary data"
        case "Markers": return "Markers"
        case let other where !other.isEmpty: return other
        default: break
        }
        let lower = asset.path.lowercased()
        if lower.hasSuffix(".ttf") || lower.hasSuffix(".otf") { return "Font" }
        if lower.hasSuffix(".png") { return "Subtitle image" }
        if lower.hasSuffix(".mxf") { return "Track file" }
        if lower.hasSuffix(".xml") { return "XML document" }
        return "Asset"
    }

    private func files() -> String {
        guard let package = report.package, !package.assets.isEmpty else { return "" }
        // A package of image subtitles lists thousands of PNGs. The first few
        // hundred say what kind of package it is; the count says the rest.
        let limit = 300
        let rows = package.assets.prefix(limit).map { asset -> String in
            let size = asset.sizeBytes.map(Self.bytes) ?? ""
            let integrity: String = {
                switch asset.hashVerified {
                case .some(true): return "<span class=\"ok\">Hash verified</span>"
                case .some(false): return "<span class=\"bad\">Hash mismatch</span>"
                case .none: return "<span class=\"zero\">Not checked</span>"
                }
            }()
            return """
            <tr><td class="path">\(esc(asset.path))</td><td>\(esc(Self.kind(of: asset)))</td>\
            <td class="num">\(esc(size))</td><td>\(integrity)</td></tr>
            """
        }.joined(separator: "\n")
        let more = package.assets.count > limit
            ? "<p class=\"none\">… and \(package.assets.count - limit) more assets, not listed.</p>" : ""
        return """
        <h2>Assets<small>as listed in the packing list</small></h2>
        <div class="card"><table class="files">
        <thead><tr><th>File</th><th>Kind</th><th class="num">Size</th><th>Integrity</th></tr></thead>
        <tbody>
        \(rows)
        </tbody></table></div>\(more)
        """
    }

    private func footer() -> String {
        var engines: [String] = []
        if !application.isEmpty { engines.append("\(application)'s own engine") }
        if let validator = report.package?.validator, !validator.isEmpty {
            engines.append("\(validator) (an open-source validator by Ymagis)")
        } else if report.checks.contains(where: { $0.source == .clairMeta }) {
            engines.append("ClairMeta (an open-source validator by Ymagis)")
        }
        let by = engines.isEmpty ? "" : " The checks were run by \(engines.joined(separator: " and "))."
        return """
        <footer>
        <p>Generated on \(esc(timestamp))\(application.isEmpty ? "" : " by \(esc(application))").\(esc(by))</p>
        <p>This report records what automated checks found in the package named above, as it was on that date. It is not a guarantee of playback on any particular cinema server.</p>
        </footer>
        """
    }

    // MARK: Assembly

    func render() -> String {
        let groups = report.groups
        let tally = DCPValidator.Report.tally(of: groups)
        let verdict = report.verdict
        let byCategory: [(Category, [Group])] = Category.allCases.compactMap { category in
            let matching = groups.filter { $0.category == category }
            return matching.isEmpty ? nil : (category, matching)
        }
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>DCP Validation Report — \(esc(report.packageName)) — \(verdict.word)</title>
        <style>\(Self.css)</style></head>
        <body><div class="page">
        \(masthead())
        \(verdictBlock(verdict, tally))
        \(facts())
        \(tiles(tally))
        \(byCategory.isEmpty ? "" : categoryTable(byCategory, tally))
        \(findings(groups))
        \(compositions())
        \(checks(byCategory))
        \(files())
        \(footer())
        </div>
        <script>\(Self.script)</script>
        </body></html>
        """
    }

    // MARK: Style

    static let css = #"""
    :root{--bg:#f3f4f6;--paper:#fff;--ink:#1c2128;--soft:#57606a;--faint:#8c959f;--line:#d0d7de;--line2:#e8ecf0;
    --pass:#1a7f37;--pass-bg:#dafbe1;--note:#0969da;--note-bg:#ddf4ff;--warn:#9a6700;--warn-bg:#fff8c5;
    --fail:#cf222e;--fail-bg:#ffebe9;--na:#6e7781;--na-bg:#eaeef2;
    --mono:ui-monospace,"SF Mono",SFMono-Regular,Menlo,Consolas,monospace;
    --sans:-apple-system,BlinkMacSystemFont,"Segoe UI","Helvetica Neue",Arial,sans-serif}
    @media (prefers-color-scheme:dark){:root{--bg:#0d1117;--paper:#161b22;--ink:#e6edf3;--soft:#9da7b3;--faint:#768390;
    --line:#30363d;--line2:#21262d;--pass:#3fb950;--pass-bg:#12261e;--note:#58a6ff;--note-bg:#121d2f;
    --warn:#d29922;--warn-bg:#272115;--fail:#f85149;--fail-bg:#2d1618;--na:#8b949e;--na-bg:#21262d}}
    *{box-sizing:border-box}
    html{-webkit-text-size-adjust:100%}
    body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.5 var(--sans)}
    .page{max-width:1040px;margin:0 auto;padding:28px 28px 56px}
    a{color:var(--note);text-decoration:none}a:hover{text-decoration:underline}
    code{font:12px var(--mono)}
    .masthead{display:flex;align-items:baseline;justify-content:space-between;gap:16px;
    border-bottom:2px solid var(--ink);padding-bottom:10px;margin-bottom:20px}
    .brand{font-size:20px;font-weight:700;letter-spacing:-.01em}
    .brand span{font-weight:400;color:var(--soft);margin-left:12px;font-size:15px;letter-spacing:0}
    .stamp{color:var(--soft);font-size:12.5px;text-align:right}
    .verdict{display:grid;grid-template-columns:auto 1fr;gap:20px;align-items:center;background:var(--paper);
    border:1px solid var(--line);border-left:6px solid var(--tone);border-radius:10px;padding:20px 22px}
    .v-pass{--tone:var(--pass);--tone-bg:var(--pass-bg)}.v-warn{--tone:var(--warn);--tone-bg:var(--warn-bg)}
    .v-fail{--tone:var(--fail);--tone-bg:var(--fail-bg)}.v-inc{--tone:var(--na);--tone-bg:var(--na-bg)}
    .seal{width:60px;height:60px;border-radius:50%;background:var(--tone-bg);color:var(--tone);
    display:grid;place-items:center;font-size:30px;font-weight:700;line-height:1}
    .v-word{font-size:12.5px;font-weight:700;letter-spacing:.09em;color:var(--tone)}
    .v-pkg{font:600 15px/1.35 var(--mono);overflow-wrap:anywhere;margin:3px 0 6px}
    .v-lead{margin:0;color:var(--soft)}
    .tool{margin:10px 0 0;padding:8px 10px;border-radius:6px;background:var(--warn-bg);color:var(--warn);font-size:13px}
    dl{margin:0}
    dt{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--faint)}
    dd{margin:1px 0 0;overflow-wrap:anywhere}
    .facts,.cpl dl{display:grid;gap:1px;background:var(--paper);overflow:hidden}
    .facts{grid-template-columns:repeat(auto-fit,minmax(165px,1fr));border:1px solid var(--line);
    border-radius:10px;margin-top:12px}
    .facts>div,.cpl dl>div{padding:9px 14px;outline:1px solid var(--line2)}
    .facts dd{font-weight:600}
    .tiles{display:grid;grid-template-columns:repeat(5,1fr);gap:12px;margin-top:12px}
    .tile{background:var(--paper);border:1px solid var(--line);border-radius:10px;padding:12px 14px}
    .tile b{display:block;font-size:26px;line-height:1.15;font-variant-numeric:tabular-nums}
    .tile span{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--soft)}
    .tile small{display:block;color:var(--faint);font-size:11.5px;margin-top:2px}
    .t-pass b{color:var(--pass)}.t-note b{color:var(--note)}.t-warn b{color:var(--warn)}.t-fail b{color:var(--fail)}
    .tile.zero b,.zero{color:var(--faint)}
    h2{font-size:16px;margin:34px 0 12px;display:flex;flex-wrap:wrap;align-items:baseline;gap:4px 12px}
    h2 small{font-weight:400;color:var(--soft);font-size:12.5px}
    h3{font-size:13px;margin:18px 0 8px;display:flex;align-items:center;gap:8px;
    text-transform:uppercase;letter-spacing:.06em;color:var(--soft)}
    h3 .n{background:var(--line2);border-radius:999px;padding:0 8px;font-size:11.5px;color:var(--ink)}
    .none{color:var(--soft);margin:0}
    .card,.cpl,details.cat{background:var(--paper);border:1px solid var(--line);border-radius:10px;overflow:hidden}
    table{width:100%;border-collapse:collapse}
    th{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--faint);text-align:left;
    font-weight:600;padding:8px 14px;border-bottom:1px solid var(--line);white-space:nowrap}
    td{padding:8px 14px;border-top:1px solid var(--line2);vertical-align:top}
    tbody tr:first-child td{border-top:0}
    .num{text-align:right;font-variant-numeric:tabular-nums;white-space:nowrap}
    .res{width:1%;white-space:nowrap;text-align:right}
    tfoot td{font-weight:600;border-top:1px solid var(--line)}
    .pill{display:inline-block;min-width:62px;text-align:center;font-size:10.5px;font-weight:700;
    letter-spacing:.06em;text-transform:uppercase;padding:2px 8px;border-radius:999px;white-space:nowrap}
    .p-pass{color:var(--pass);background:var(--pass-bg)}.p-note{color:var(--note);background:var(--note-bg)}
    .p-warn{color:var(--warn);background:var(--warn-bg)}.p-fail{color:var(--fail);background:var(--fail-bg)}
    .p-na{color:var(--na);background:var(--na-bg)}
    .finding{background:var(--paper);border:1px solid var(--line);border-left:4px solid var(--tone);
    border-radius:8px;padding:12px 16px;margin:8px 0}
    .f-fail{--tone:var(--fail)}.f-warn{--tone:var(--warn)}.f-note{--tone:var(--note)}
    .f-head{display:flex;flex-wrap:wrap;align-items:baseline;gap:6px 10px}
    .f-name{font-weight:600}
    .f-cat{font-size:12.5px;color:var(--soft)}
    .f-comment{margin:8px 0 0;padding:8px 10px;border-radius:6px;background:var(--bg);color:var(--soft);font-size:13px}
    .f-rows{list-style:none;margin:8px 0 0;padding:0}
    .f-rows li{padding:6px 0;border-top:1px solid var(--line2)}
    .subj{font:12px var(--mono);color:var(--soft);overflow-wrap:anywhere}
    .msg{overflow-wrap:anywhere}
    .within{margin-top:6px;color:var(--soft)}
    .rest{color:var(--soft);font-style:italic}
    .cmt{color:var(--soft);margin-top:6px}
    .f-foot{margin-top:6px;padding-top:6px;border-top:1px solid var(--line2);font-size:12px;color:var(--faint);overflow-wrap:anywhere}
    .cpl{margin:8px 0}
    .cpl-title{display:flex;align-items:baseline;justify-content:space-between;gap:10px;padding:11px 14px;
    border-bottom:1px solid var(--line2);font:600 13.5px/1.4 var(--mono);overflow-wrap:anywhere}
    .cpl dl{grid-template-columns:repeat(4,1fr)}
    .cpl .wide{grid-column:span 2}.cpl .wide dd{font:12.5px var(--mono)}
    .toolbar{display:flex;flex-wrap:wrap;gap:10px;align-items:center;margin:0 0 10px}
    .toolbar input[type=search]{flex:1;min-width:220px;border:1px solid var(--line);border-radius:8px;
    padding:7px 10px;background:var(--paper);color:var(--ink);font:inherit}
    .toolbar label{display:flex;gap:6px;align-items:center;color:var(--soft);font-size:13px}
    .toolbar button{border:1px solid var(--line);background:var(--paper);color:var(--ink);border-radius:8px;
    padding:6px 10px;font:inherit;font-size:13px;cursor:pointer}
    details.cat{margin:8px 0}
    summary{cursor:pointer;list-style:none}
    summary::-webkit-details-marker{display:none}
    summary::before{content:"";display:inline-block;width:6px;height:6px;margin:0 10px 2px 2px;
    border-right:1.5px solid var(--faint);border-bottom:1.5px solid var(--faint);transform:rotate(-45deg);
    transition:transform .12s}
    details[open]>summary::before{transform:rotate(45deg)}
    details.cat>summary{display:flex;align-items:center;gap:12px;padding:12px 14px}
    details.cat>summary::before{flex:none;margin:0 2px 2px 4px}
    .cat-title{font-weight:600;flex:1}
    .cat-count{color:var(--soft);font-size:12.5px}
    .cat-scope{margin:0;padding:0 14px 10px 36px;color:var(--soft);font-size:13px}
    table.checks{border-top:1px solid var(--line)}
    td.st{width:1%;white-space:nowrap}
    td.ck summary{display:flex;align-items:baseline}
    td.ck summary::before{flex:none}
    td.ap{color:var(--soft);font-size:12.5px;max-width:190px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    td.rf{color:var(--soft);font-size:12.5px;width:22%}
    .more{margin:8px 0 2px;padding:8px 10px;border-radius:6px;background:var(--bg);font-size:12.5px}
    .meta{color:var(--soft)}
    .runs{list-style:none;margin:6px 0 0;padding:0}
    .runs li{display:flex;gap:8px;padding:3px 0;align-items:baseline}
    .runs i{flex:none;width:7px;height:7px;border-radius:50%;background:var(--tone);transform:translateY(-1px)}
    .r-pass{--tone:var(--pass)}.r-note{--tone:var(--note)}.r-warn{--tone:var(--warn)}.r-fail{--tone:var(--fail)}.r-na{--tone:var(--na)}
    td.path{font:12px var(--mono);overflow-wrap:anywhere}
    .ok{color:var(--pass)}.bad{color:var(--fail);font-weight:600}
    footer{margin-top:36px;padding-top:12px;border-top:1px solid var(--line);color:var(--soft);font-size:12px}
    footer p{margin:0 0 4px}
    [hidden]{display:none!important}
    @media screen and (max-width:760px){.page{padding:18px 14px 40px}.tiles{grid-template-columns:repeat(2,1fr)}
    .verdict{grid-template-columns:1fr}.rf,.ap{display:none}.cpl dl{grid-template-columns:repeat(2,1fr)}}
    @page{margin:14mm 12mm}
    @media print{:root{--bg:#fff;--paper:#fff;--ink:#111;--soft:#444;--faint:#666;--line:#bbb;--line2:#ddd;
    --pass:#1a7f37;--pass-bg:#e9f7ec;--note:#0969da;--note-bg:#e8f2fd;--warn:#7d5300;--warn-bg:#fbf3d0;
    --fail:#b3261e;--fail-bg:#fbe9e7;--na:#555;--na-bg:#eee}
    body{font-size:12px}.page{max-width:none;padding:0}.toolbar{display:none}
    .cpl dl{grid-template-columns:repeat(3,1fr)}td.rf{width:26%}
    .verdict,.tile,.finding,.cpl,tr{break-inside:avoid}h2,h3,summary{break-after:avoid}
    a{color:inherit}}
    """#

    // MARK: Behaviour
    //
    // Optional: the report reads top to bottom without it. It filters the
    // check tables and opens every family before printing.

    static let script = #"""
    (function(){
      var q=document.getElementById('q'),only=document.getElementById('only');
      if(!q)return;
      var cats=[].slice.call(document.querySelectorAll('details.cat'));
      var initial=cats.map(function(c){return c.open;});
      function apply(){
        var s=q.value.trim().toLowerCase(),issues=only.checked,active=s!==''||issues;
        cats.forEach(function(c,i){
          var shown=0;
          [].forEach.call(c.querySelectorAll('tbody tr'),function(r){
            var st=r.getAttribute('data-st');
            var ok=(s===''||r.textContent.toLowerCase().indexOf(s)>=0)&&(!issues||(st!=='pass'&&st!=='na'));
            r.hidden=!ok;if(ok)shown++;
          });
          c.hidden=shown===0;
          c.open=active?shown>0:initial[i];
        });
      }
      q.addEventListener('input',apply);only.addEventListener('change',apply);
      function all(open){cats.forEach(function(c){c.open=open;});}
      document.getElementById('openall').addEventListener('click',function(){all(true);});
      document.getElementById('closeall').addEventListener('click',function(){all(false);});
      var before=null;
      window.addEventListener('beforeprint',function(){before=cats.map(function(c){return c.open;});all(true);});
      window.addEventListener('afterprint',function(){if(before)cats.forEach(function(c,i){c.open=before[i];});});
    })();
    """#
}
