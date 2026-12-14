import SwiftUI
import AppKit

/// Everything one open document needs beyond its text: typesetting, the PDF, and the AI features.
@Observable
final class Workspace {
    var fileURL: URL?
    let untitledID = UUID()
    private(set) weak var editor: LaTeXTextView?
    private(set) var text = ""
    private var version = 0

    init(fileURL: URL?) { self.fileURL = fileURL }

    // MARK: Editor wiring

    func attach(_ tv: LaTeXTextView) {
        editor = tv
        text = tv.string
        tv.labelProvider = { [weak self] in self?.labels ?? [] }
        tv.citationProvider = { [weak self] in self?.citationKeys() ?? [] }
        tv.onEscape = { [weak self] in
            guard let self else { return false }
            if inline != nil { discardInline(); return true }
            if showInlineBar { showInlineBar = false; return true }
            return false
        }
        compile()
        if UserDefaults.standard.bool(forKey: "autocomplete"), let p = store.profile(for: .complete) { LLM.warmUp(p) }
        DebugSnapshot.demo(self)
        takePendingLine()
        goToObserver = NotificationCenter.default.addObserver(forName: Self.goToLine, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.takePendingLine() }
        }
        saveObserver = NotificationCenter.default.addObserver(forName: TeXDocument.didWrite, object: nil, queue: .main) { [weak self] note in
            let written = note.object as? String
            MainActor.assumeIsolated { self?.documentWritten(written) }
        }
    }

    func textDidChange() {
        guard let editor else { return }
        text = editor.string
        version += 1
        if !findings.isEmpty { refreshMarks() }
        scheduleGhostCompletion()
    }

    func selectionDidChange() {
        let sel = editor?.selectedRange() ?? NSRange()
        hasSelection = sel.length > 0
    }

    var hasSelection = false

    var selectedText: String {
        guard let e = editor else { return "" }
        return (e.string as NSString).substring(with: e.selectedRange())
    }

    var fileName: String { fileURL?.lastPathComponent ?? "Untitled.tex" }

    // MARK: Structure

    struct Heading: Identifiable, Hashable {
        let id = UUID()
        var level: Int
        var title: String
        var line: Int
    }

    var outline: [Heading] {
        let levels = ["part": 0, "chapter": 1, "section": 2, "subsection": 3, "subsubsection": 4]
        var out: [Heading] = []
        var line = 0
        for l in text.split(separator: "\n", omittingEmptySubsequences: false) {
            line += 1
            let t = l.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("\\"), let m = t.range(of: #"^\\(part|chapter|section|subsection|subsubsection)\*?\{(.*)\}"#,
                                                    options: .regularExpression) else { continue }
            let cmd = t[m].dropFirst().prefix { $0.isLetter }
            var title = String(t[m].drop { $0 != "{" }.dropFirst().dropLast())
            if let close = title.firstIndex(of: "}"), !title.contains("{") { title = String(title[..<close]) }
            out.append(Heading(level: levels[String(cmd)] ?? 2, title: title, line: line))
        }
        return out
    }

    var labels: [String] { matches(#"\\label\{([^}]+)\}"#, in: text) }

    private func matches(_ pattern: String, in s: String) -> [String] {
        let re = try! NSRegularExpression(pattern: pattern)
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap {
            Range($0.range(at: 1), in: s).map { String(s[$0]) }
        }
    }

    /// Keys from \bibitem and from the .bib files the document names.
    func citationKeys() -> [String] {
        var keys = matches(#"\\bibitem(?:\[[^\]]*\])?\{([^}]+)\}"#, in: text)
        guard let dir = fileURL?.deletingLastPathComponent() else { return keys }
        var bibs = matches(#"\\addbibresource\{([^}]+)\}"#, in: text)
        for list in matches(#"\\bibliography\{([^}]+)\}"#, in: text) {
            bibs += list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        for b in bibs {
            let url = dir.appendingPathComponent(b.hasSuffix(".bib") ? b : b + ".bib")
            if let s = try? String(contentsOf: url, encoding: .utf8) { keys += matches(#"@\w+\s*\{\s*([^,\s]+)\s*,"#, in: s) }
        }
        return keys
    }

    var wordCount: Int {
        var s = text
        if let r = s.range(of: "\\begin{document}") { s = String(s[r.upperBound...]) }
        s = s.replacingOccurrences(of: #"(?<!\\)%.*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\$[^$]*\$"#, with: " x ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\(begin|end|label|ref|eqref|cite\w*|usepackage|includegraphics)(\[[^\]]*\])?\{[^}]*\}"#,
                                   with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\\[a-zA-Z@]+\*?"#, with: " ", options: .regularExpression)
        return s.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "-" }.count
    }

    // MARK: Typesetting

    let compiler = Compiler()
    var isCompiling = false
    var result: CompileResult?
    var pdfURL: URL?
    var pdfVersion = 0
    var showLog = false
    private var compiledSource: URL?
    private var compiledVersion = -1
    private var saveObserver: NSObjectProtocol?
    private var saveCheck: Task<Void, Never>?

    var engine: Engine {
        if let m = text.range(of: #"%\s*!T[eE]X\s+(TS-)?program\s*=\s*(\w+)"#, options: .regularExpression) {
            let name = text[m].split(separator: "=").last?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            if let e = Engine(rawValue: name) { return e }
        }
        if engineOverride == nil, needsUnicodeEngine { return .xelatex }
        return engineOverride ?? Engine(rawValue: UserDefaults.standard.string(forKey: "engine") ?? "") ?? .pdflatex
    }
    var engineOverride: Engine?

    private static let unicodeOnly = #"\\(?:usepackage|RequirePackage)(?:\[[^\]]*\])?\{[^}]*\b(?:fontspec|unicode-math|polyglossia)\b"#

    /// The document, or a local .sty/.cls it loads (e.g. \usepackage{../mystyle}), needs XeLaTeX or LuaLaTeX.
    var needsUnicodeEngine: Bool {
        if text.range(of: Self.unicodeOnly, options: .regularExpression) != nil { return true }
        guard let dir = fileURL?.deletingLastPathComponent() else { return false }
        var names = matches(#"\\(?:usepackage|RequirePackage)(?:\[[^\]]*\])?\{([^}]+)\}"#, in: text).map { ($0, "sty") }
        names += matches(#"\\documentclass(?:\[[^\]]*\])?\{([^}]+)\}"#, in: text).map { ($0, "cls") }
        for (list, ext) in names {
            for name in list.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !name.isEmpty {
                let file = name.hasSuffix(".\(ext)") ? name : "\(name).\(ext)"
                for d in Compiler.searchDirs(from: dir)
                where Self.localStyleNeedsUnicode(d.appendingPathComponent(file).standardizedFileURL) { return true }
            }
        }
        return false
    }

    /// Cached by modification date, since `engine` is read on every redraw of the toolbar.
    private static var styleCache: [URL: (Date, Bool)] = [:]
    private static func localStyleNeedsUnicode(_ url: URL) -> Bool {
        guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        if let c = styleCache[url], c.0 == date { return c.1 }
        let s = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let needs = s.range(of: unicodeOnly, options: .regularExpression) != nil
        styleCache[url] = (date, needs)
        return needs
    }

    /// `% !TEX root = main.tex`: this file is part of a bigger document.
    var rootFile: URL? {
        guard let dir = fileURL?.deletingLastPathComponent(),
              let m = text.range(of: #"%\s*!T[eE]X\s+root\s*=\s*(.+)"#, options: .regularExpression) else { return nil }
        let name = text[m].split(separator: "=", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? nil : dir.appendingPathComponent(name).standardizedFileURL
    }

    /// Some document was written to disk. Typeset this one if it was this document, it changed since the
    /// last typeset, and it was a real save (⌘S): an autosave leaves the document marked as edited.
    private func documentWritten(_ written: String?) {
        if let written, written == editor?.string { savedText = written }
        guard UserDefaults.standard.object(forKey: "typesetOnSave") as? Bool ?? true,
              let editor, written == editor.string, version != compiledVersion else { return }
        let doc = editor.window?.windowController?.document as? NSDocument
            ?? fileURL.flatMap { NSDocumentController.shared.document(for: $0) }
        saveCheck?.cancel()
        saveCheck = Task { [weak self] in
            // the edited flag is cleared once the write finishes
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                if doc?.isDocumentEdited == false {
                    if version != compiledVersion { compile() }
                    return
                }
            }
        }
    }

    func compile() {
        saveCheck?.cancel()
        let root = rootFile
        if let root, let fileURL, let doc = NSDocumentController.shared.document(for: fileURL), doc.isDocumentEdited {
            // the main file reads this one from disk: save it first
            doc.save(to: fileURL, ofType: doc.fileType ?? "org.tug.tex", for: .saveOperation) { [weak self] _ in
                self?.runCompile(root: root)
            }
            return
        }
        runCompile(root: root)
    }

    private var compileGeneration = 0

    private func runCompile(root: URL?) {
        let snapshot = editor?.string ?? text
        compiledVersion = version
        let engine = self.engine
        isCompiling = true
        compileGeneration += 1
        let generation = compileGeneration
        Task {
            var r = await compiler.compile(text: snapshot, fileURL: fileURL, untitledID: untitledID,
                                           engine: engine, rootOnDisk: root)
            // a newer run replaced this one
            guard generation == compileGeneration else { return }
            isCompiling = false
            r.issues = r.issues.map(locate)
            result = r
            compiledSource = root ?? Compiler.cacheDir(for: fileURL, untitledID: untitledID)
                .appendingPathComponent("\(fileURL?.deletingPathExtension().lastPathComponent ?? "untitled").tex")
            if let pdf = r.pdfURL {
                pdfURL = pdf
                pdfVersion += 1
                copyPDFBesideSource(pdf, root: root)
            }
            (editor?.enclosingScrollView?.verticalRulerView as? LineNumberRuler)?.errorLines =
                Set(r.issues.filter { $0.kind == .error && $0.inCurrentFile }.compactMap(\.line))
        }
    }

    /// Finds the line of an error TeX reported without one, from the source it quoted.
    private func locate(_ issue: Issue) -> Issue {
        guard issue.line == nil, let ex = issue.excerpt else { return issue }
        // TeX prints tokens with spaces after control words: match loosely on the first few tokens
        let tokens = ex.replacingOccurrences(of: "\\par", with: " ").split(whereSeparator: \.isWhitespace).prefix(4)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !tokens.isEmpty, let re = try? NSRegularExpression(pattern: tokens.joined(separator: #"\s*"#)) else { return issue }
        let s = editor?.string ?? text
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) else { return issue }
        var i = issue
        i.line = s[..<r.lowerBound].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        return i
    }

    private func copyPDFBesideSource(_ pdf: URL, root: URL?) {
        guard UserDefaults.standard.object(forKey: "copyPDF") as? Bool ?? true,
              let src = root ?? fileURL else { return }
        let dest = src.deletingPathExtension().appendingPathExtension("pdf")
        let fm = FileManager.default
        try? fm.removeItem(at: dest)
        try? fm.copyItem(at: pdf, to: dest)
    }

    var errorCount: Int { result?.issues.filter { $0.kind == .error }.count ?? 0 }
    var warningCount: Int { result?.issues.filter { $0.kind != .error }.count ?? 0 }

    // MARK: SyncTeX

    let pdfSearch = PDFSearch()

    struct PDFTarget: Equatable { var spot: SyncTeX.PDFSpot; var token = UUID()
        static func == (a: PDFTarget, b: PDFTarget) -> Bool { a.token == b.token } }
    var pdfTarget: PDFTarget?

    func showInPDF() {
        guard let pdf = pdfURL, let editor else { return }
        let source: URL
        if rootFile != nil, let fileURL { source = fileURL } else if let s = compiledSource { source = s } else { return }
        let line = editor.currentLine
        Task {
            if let spot = await SyncTeX.pdfSpot(pdf: pdf, source: source, line: line, column: 1) {
                pdfTarget = PDFTarget(spot: spot)
            }
        }
    }

    func jumpFromPDF(page: Int, x: Double, y: Double) {
        guard let pdf = pdfURL else { return }
        Task {
            guard let hit = await SyncTeX.sourceLine(pdf: pdf, page: page, x: x, y: y) else { return }
            let name = (hit.file as NSString).lastPathComponent
            let mine = [compiledSource?.lastPathComponent, fileURL?.lastPathComponent].compactMap { $0 }
            if mine.contains(name) || rootFile == nil {
                editor?.goTo(line: hit.line)
            } else {
                let url = URL(fileURLWithPath: hit.file).standardizedFileURL
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
        }
    }

    /// The file an issue points at, when it is the open document or another file of this project
    /// (an \input chapter, a local .sty). TeX's own packages are left alone.
    func location(of issue: Issue) -> (url: URL?, line: Int)? {
        guard let line = issue.line else { return nil }
        if issue.inCurrentFile { return (nil, line) }
        guard let file = issue.file, let dir = fileURL?.deletingLastPathComponent() else { return nil }
        let url = (file.hasPrefix("/") ? URL(fileURLWithPath: file) : dir.appendingPathComponent(file)).standardizedFileURL
        let roots = Compiler.searchDirs(from: dir).map(\.path)
        guard roots.contains(where: { url.path.hasPrefix($0 + "/") }),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, line)
    }

    func reveal(_ issue: Issue) {
        guard let loc = location(of: issue) else { return }
        guard let url = loc.url, url != fileURL?.standardizedFileURL else { editor?.goTo(line: loc.line); return }
        // another file: open it (or bring it forward) and jump there
        Self.pendingLines[url.path] = loc.line
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in
            NotificationCenter.default.post(name: Self.goToLine, object: url)
        }
    }

    func revealFirstError() {
        if let i = result?.issues.first(where: { $0.kind == .error && location(of: $0) != nil }) { reveal(i) }
    }

    static let goToLine = Notification.Name("QuireGoToLine")
    static var pendingLines: [String: Int] = [:]
    private var goToObserver: NSObjectProtocol?

    private func takePendingLine() {
        guard let path = fileURL?.standardizedFileURL.path, let line = Self.pendingLines.removeValue(forKey: path) else { return }
        DispatchQueue.main.async { [weak self] in self?.editor?.goTo(line: line) }
    }

    // MARK: Formatting commands

    func wrap(_ prefix: String, _ suffix: String) { editor?.wrapSelection(prefix, suffix) }
    func toggleComment() { editor?.toggleComment() }

    // MARK: AI · inline write / edit

    struct InlineEdit {
        var range: NSRange
        var original: String
        var proposed = ""
        var instruction: String
        var isStreaming = true
        var error: String?
    }

    var showInlineBar = false
    var inlineFocusToken = 0
    var inline: InlineEdit?
    private var aiTask: Task<Void, Never>?
    var store: ModelStore { .shared }

    func openInlineBar() {
        showInlineBar = true
        inlineFocusToken += 1
    }

    func runInline(_ instruction: String) {
        guard let editor, let profile = store.profile(for: .write) else { return }
        let ns = editor.string as NSString
        let sel = editor.selectedRange()
        let before = ns.substring(with: NSRange(location: max(0, sel.location - 8000), length: min(8000, sel.location)))
        let afterStart = NSMaxRange(sel)
        let after = ns.substring(with: NSRange(location: afterStart, length: min(3000, ns.length - afterStart)))
        let original = ns.substring(with: sel)
        let req = AIService.editRequest(instruction: instruction, selection: original, before: before, after: after,
                                        documentOutline: outline.map(\.title).joined(separator: " · "))
        inline = InlineEdit(range: sel, original: original, instruction: instruction)
        showInlineBar = false
        refreshMarks()
        stream(profile, req) { [weak self] chunk in self?.inline?.proposed += chunk } done: { [weak self] error in
            guard let self, inline != nil else { return }
            inline?.isStreaming = false
            inline?.error = error
            inline?.proposed = AIService.cleanEdit(inline?.proposed ?? "", original: original)
        }
    }

    func retryInline() {
        guard let i = inline else { return }
        editor?.setSelectedRange(i.range)
        runInline(i.instruction)
    }

    func acceptInline() {
        guard let i = inline, !i.isStreaming, let editor else { return }
        let ns = editor.string as NSString
        guard NSMaxRange(i.range) <= ns.length, ns.substring(with: i.range) == i.original else {
            inline?.error = "The text changed while the AI was writing. Retry to start over."
            return
        }
        inline = nil
        editor.replace(i.range, with: i.proposed, select: true)
        refreshMarks()
    }

    func discardInline() {
        aiTask?.cancel()
        inline = nil
        refreshMarks()
    }

    func fixWithAI(_ issue: Issue) {
        guard let editor, let line = issue.line, issue.inCurrentFile, let profile = store.profile(for: .write) else { return }
        let first = max(1, line - 6), last = line + 6
        guard let r1 = editor.range(ofLine: first) else { return }
        var r2 = editor.range(ofLine: last) ?? editor.range(ofLine: editor.currentLine) ?? r1
        if NSMaxRange(r2) < NSMaxRange(r1) { r2 = r1 }
        let ns = editor.string as NSString
        var range = NSRange(location: r1.location, length: NSMaxRange(r2) - r1.location)
        if range.length == 0 { range = NSRange(location: r1.location, length: ns.length - r1.location) }
        let original = ns.substring(with: range)
        let numbered = original.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .map { "\(first + $0.offset): \($0.element)" }.joined(separator: "\n")
        let preamble = String(text.components(separatedBy: "\\begin{document}").first?.prefix(4000) ?? "")
        let req = AIService.fixRequest(error: issue.message, numberedSnippet: numbered, preamble: preamble)
        inline = InlineEdit(range: range, original: original, instruction: "Fix: \(issue.message)")
        editor.scrollRangeToVisible(range)
        refreshMarks()
        stream(profile, req) { [weak self] chunk in self?.inline?.proposed += chunk } done: { [weak self] error in
            guard let self, inline != nil else { return }
            inline?.isStreaming = false
            inline?.error = error
            inline?.proposed = AIService.cleanEdit(inline?.proposed ?? "", original: original)
        }
    }

    private func stream(_ profile: ModelProfile, _ req: LLMRequest, chunk: @escaping (String) -> Void,
                        done: @escaping (String?) -> Void) {
        aiTask?.cancel()
        guard profile.isReady else {
            done("“\(profile.name)” isn’t set up yet. Add its API key or model in Settings → Models.")
            return
        }
        aiTask = Task {
            do {
                for try await c in LLM.stream(profile, req) {
                    if Task.isCancelled { return }
                    chunk(c)
                }
                done(nil)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { done(error.localizedDescription) }
            }
        }
    }

    // MARK: AI · review

    var findings: [AIService.Finding] = []
    var isReviewing = false
    var reviewError: String?
    var reviewFocus = AIService.reviewFoci[0]
    var reviewSelectionOnly = false
    var reviewExtra = ""
    private var reviewTask: Task<Void, Never>?

    func runReview() {
        guard let profile = store.profile(for: .review) else { return }
        guard profile.isReady else { reviewError = "“\(profile.name)” isn’t set up yet. Open Settings → Models."; return }
        let source = reviewSelectionOnly && hasSelection ? selectedText : (editor?.string ?? text)
        let req = AIService.reviewRequest(focus: reviewFocus.prompt, extra: reviewExtra, text: source)
        isReviewing = true
        reviewError = nil
        findings = []
        refreshMarks()
        reviewTask?.cancel()
        reviewTask = Task {
            do {
                let raw = try await LLM.complete(profile, req)
                guard !Task.isCancelled else { return }
                if let f = AIService.parseFindings(raw) {
                    findings = f
                    if f.isEmpty { reviewError = "No issues found." }
                } else {
                    reviewError = "The model didn’t return a readable review. Its answer:\n\n" + String(raw.prefix(1500))
                }
            } catch {
                if !Task.isCancelled { reviewError = error.localizedDescription }
            }
            isReviewing = false
            refreshMarks()
        }
    }

    func cancelReview() { reviewTask?.cancel(); isReviewing = false }

    func range(of finding: AIService.Finding) -> NSRange? {
        guard let s = editor?.string, !finding.quote.isEmpty else { return nil }
        let ns = s as NSString
        let r = ns.range(of: finding.quote)
        if r.location != NSNotFound { return r }
        // models sometimes reflow whitespace: match it loosely
        let words = finding.quote.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty, let re = try? NSRegularExpression(pattern: words.joined(separator: #"\s+"#)) else { return nil }
        return re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length))?.range
    }

    func revealFinding(_ f: AIService.Finding) {
        guard let r = range(of: f), let editor else { return }
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(r)
        editor.scrollRangeToVisible(r)
        editor.showFindIndicator(for: r)
    }

    func applyFinding(_ f: AIService.Finding) {
        guard let r = range(of: f), let editor else { return }
        editor.replace(r, with: f.suggestion, select: true)
        dismissFinding(f)
    }

    func dismissFinding(_ f: AIService.Finding) {
        findings.removeAll { $0.id == f.id }
        refreshMarks()
    }

    static func color(for s: AIService.Finding.Severity) -> NSColor {
        switch s {
        case .high: .systemRed
        case .medium: .systemOrange
        case .low: .systemBlue
        }
    }

    func refreshMarks() {
        var marks = findings.compactMap { f in range(of: f).map { ($0, Self.color(for: f.severity)) } }
        if let i = inline { marks.append((i.range, .controlAccentColor)) }
        editor?.setMarks(marks)
    }

    // MARK: AI · chat

    struct ChatEntry: Identifiable { let id = UUID(); var turn: ChatTurn; var error: String? }
    var chat: [ChatEntry] = []
    var isChatting = false
    var chatIncludesDocument = true
    private var chatTask: Task<Void, Never>?

    func sendChat(_ message: String) {
        let msg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty, let profile = store.profile(for: .write) else { return }
        chat.append(ChatEntry(turn: ChatTurn(role: .user, text: msg)))
        let turns = chat.filter { $0.error == nil }.map(\.turn)
        chat.append(ChatEntry(turn: ChatTurn(role: .assistant, text: "")))
        let index = chat.count - 1
        guard profile.isReady else {
            chat[index].error = "“\(profile.name)” isn’t set up yet. Open Settings → Models."
            return
        }
        let system = AIService.chatSystem(document: chatIncludesDocument ? (editor?.string ?? text) : nil,
                                          selection: hasSelection ? selectedText : nil, fileName: fileName)
        isChatting = true
        chatTask?.cancel()
        chatTask = Task {
            do {
                for try await c in LLM.stream(profile, LLMRequest(system: system, turns: turns)) {
                    guard index < chat.count else { break }
                    chat[index].turn.text += c
                }
            } catch {
                if index < chat.count, !Task.isCancelled { chat[index].error = error.localizedDescription }
            }
            isChatting = false
        }
    }

    func stopChat() { chatTask?.cancel(); isChatting = false }
    func clearChat() { stopChat(); chat = [] }

    func insert(_ snippet: String, replacingSelection: Bool) {
        guard let editor else { return }
        let sel = editor.selectedRange()
        editor.replace(replacingSelection ? sel : NSRange(location: NSMaxRange(sel), length: 0), with: snippet, select: true)
        editor.window?.makeFirstResponder(editor)
    }

    // MARK: AI · ghost autocomplete

    private var ghostTask: Task<Void, Never>?
    /// The document as last saved: what cloud models get as their cached context.
    /// It only changes on save, so the cache stays warm while typing.
    private var savedText: String?

    private func scheduleGhostCompletion() {
        ghostTask?.cancel()
        guard UserDefaults.standard.bool(forKey: "autocomplete"), let editor,
              let profile = store.profile(for: .complete), profile.isReady, inline == nil else { return }
        let sel = editor.selectedRange()
        let ns = editor.string as NSString
        guard sel.length == 0, Self.suggestionFits(ns, at: sel.location) else { return }
        let v = version
        let loc = sel.location
        if savedText == nil { savedText = editor.string }
        let document = savedText
        let outlineText = outline.map { String(repeating: "  ", count: max(0, $0.level - 1)) + $0.title }.joined(separator: "\n")
        ghostTask = Task {
            try? await Task.sleep(for: .milliseconds(profile.kind == .apple || profile.isLocal ? 400 : 650))
            guard !Task.isCancelled, v == version else { return }
            let before = ns.substring(with: NSRange(location: max(0, loc - 8000), length: min(8000, loc)))
            let after = ns.substring(with: NSRange(location: loc, length: min(2000, ns.length - loc)))
            let req = AIService.completionRequest(before: before, after: after, outline: outlineText,
                                                  document: document, profile: profile)
            guard let raw = try? await LLM.complete(profile, req), !Task.isCancelled, v == version,
                  self.editor?.ghost == nil else { return }
            let s = AIService.cleanSuggestion(raw, before: before)
            self.editor?.showGhost(s, at: loc)
        }
    }

    /// Suggest only where a suggestion makes sense: at the end of a word or sentence, with nothing but
    /// whitespace or a closing bracket after the cursor, and never in math, a comment or a command name.
    static func suggestionFits(_ ns: NSString, at loc: Int) -> Bool {
        guard loc > 0 else { return false }
        if loc < ns.length {
            let next = ns.character(at: loc)
            guard [10, 32, 9, 125, 93].contains(next) else { return false } // \n space tab } ]
        }
        let prev = Character(UnicodeScalar(ns.character(at: loc - 1)) ?? " ")
        // just after a space or punctuation, i.e. a word was just finished
        guard prev == " " || ",.;:!?)".contains(prev) else { return false }
        let lineRange = ns.lineRange(for: NSRange(location: loc - 1, length: 0))
        let line = ns.substring(with: NSRange(location: lineRange.location, length: loc - lineRange.location))
        // a blank or nearly empty line, a comment, or a line of preamble commands
        guard line.trimmingCharacters(in: .whitespaces).count >= 3 else { return false }
        if line.range(of: #"(^|[^\\])%"#, options: .regularExpression) != nil { return false }
        if line.trimmingCharacters(in: .whitespaces).hasPrefix("\\") && !line.contains(" ") { return false }
        // in the preamble
        let head = ns.substring(to: loc)
        if head.contains("\\documentclass") && !head.contains("\\begin{document}") { return false }
        return !inMath(head)
    }

    /// Whether the end of `head` is inside math: $…$, \(…\), \[…\] or a display-math environment.
    static func inMath(_ head: String) -> Bool {
        // a line break \\[4pt] is not display math: blank out escaped backslashes first
        let tail = String(head.suffix(4000)).replacingOccurrences(of: "\\\\", with: "  ")
        // display environments
        let envs = "equation|align|gather|multline|eqnarray|displaymath|math|flalign|alignat"
        let open = tail.ranges(of: try! Regex("\\\\begin\\{(\(envs))\\*?\\}")).last?.lowerBound
        let close = tail.ranges(of: try! Regex("\\\\end\\{(\(envs))\\*?\\}")).last?.lowerBound
        if let o = open, close == nil || close! < o { return true }
        if let o = tail.range(of: "\\[", options: .backwards)?.lowerBound,
           tail.range(of: "\\]", options: .backwards).map({ $0.lowerBound < o }) ?? true { return true }
        if let o = tail.range(of: "\\(", options: .backwards)?.lowerBound,
           tail.range(of: "\\)", options: .backwards).map({ $0.lowerBound < o }) ?? true { return true }
        // inline $…$: count unescaped dollars in the current paragraph
        let para = tail.components(separatedBy: "\n\n").last ?? tail
        var dollars = 0
        var escaped = false
        for c in para {
            if c == "\\" { escaped.toggle(); continue }
            if c == "$" && !escaped { dollars += 1 }
            escaped = false
        }
        return dollars % 2 == 1
    }
}

// MARK: - Focused value for menu commands

struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
    var workspace: Workspace? {
        get { self[WorkspaceKey.self] }
        set { self[WorkspaceKey.self] = newValue }
    }
}
