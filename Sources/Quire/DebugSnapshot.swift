import AppKit

/// For checking layout without a screen: set QUIRE_SNAPSHOT_DIR and each window is written out as PNGs
/// a few seconds after launch. QUIRE_DEMO=ai fills the AI views with sample content first.
enum DebugSnapshot {
    static let dir = ProcessInfo.processInfo.environment["QUIRE_SNAPSHOT_DIR"].map(URL.init(fileURLWithPath:))

    static func start() {
        guard dir != nil else { return }
        for delay in [5.0, 9.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { capture(tag: "\(Int(delay))s") }
        }
    }

    /// QUIRE_AI_TEST=<file.tex>: run an AI review with the review model, print the findings, quit.
    static func aiSelfTest() {
        guard let path = ProcessInfo.processInfo.environment["QUIRE_AI_TEST"],
              let text = try? String(contentsOfFile: path, encoding: .utf8),
              var profile = ModelStore.shared.profile(for: .review) else { return }
        if let kind = ProcessInfo.processInfo.environment["QUIRE_AI_KIND"].flatMap(ProviderKind.init(rawValue:)),
           let base = ProcessInfo.processInfo.environment["QUIRE_AI_BASE"] {
            profile = ModelProfile(name: "mock \(kind.rawValue)", kind: kind, model: "mock-model", baseURL: base)
        }
        Task {
            print("model:", profile.name)
            do {
                let raw = try await LLM.complete(profile, AIService.reviewRequest(focus: AIService.reviewFoci[0].prompt, extra: "", text: text))
                let f = AIService.parseFindings(raw)
                print("parsed:", f.map { "\($0.count) findings" } ?? "FAILED\n\(raw)")
                for x in f ?? [] {
                    let found = (text as NSString).range(of: x.quote).location != NSNotFound
                    print("- [\(x.severity)] \(x.category): \(x.issue)\n  quote found: \(found) → \(x.suggestion)")
                }
                let edit = try await LLM.complete(profile, AIService.editRequest(instruction: "Fix grammar", selection: "It is a very very important result that is used alot.", before: "", after: "", documentOutline: ""))
                print("edit:", AIService.cleanEdit(edit, original: "x"))
            } catch { print("error:", error.localizedDescription) }
            exit(0)
        }
    }

    /// QUIRE_COMPLETION_TEST=1: open the real completion list in an off-screen editor, press keys, print the results, quit.
    static func completionSelfTest() {
        guard ProcessInfo.processInfo.environment["QUIRE_COMPLETION_TEST"] != nil else { return }
        setvbuf(stdout, nil, _IONBF, 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { runCompletionCases() }
    }

    private static func runCompletionCases() {
        let storage = NSTextStorage()
        let lm = NSLayoutManager(); storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 600, height: 10_000)); lm.addTextContainer(tc)
        let tv = LaTeXTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: tc)
        let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = tv
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(tv)
        // (start text, caret, keys to press in the list, expected text, expected caret)
        let cases: [(String, Int, [UInt16], String, Int)] = [
            ("\\use", 4, [48], "\\usepackage{}", 12),
            ("\\usepackage{math}", 16, [48], "\\usepackage{mathtools}", 22),
            ("\\sec", 4, [125, 48], "\\section*{}", 10),
            // Return closes the list without inserting the suggestion, and starts a new line
            ("\\fr", 3, [36], "\\fr\n", 4),
            ("\\begin{ite}", 10, [48], "\\begin{itemize}\n  \n\\end{itemize}", 18),
            ("see \\ref{}", 9, [48], "see \\ref{sec:a}", 15),
        ]
        // typed letter by letter; the list must open by itself and keep working while typing
        let typed: [(String, Int, String, String, Int)] = [
            ("\\usepackage{}", 12, "math⇥", "\\usepackage{mathtools}", 22),
            // macOS preselects the entry used last, so accept any package here
            ("\\usepackage{m}", 13, "⌫⇥", "re:^\\\\usepackage\\{[a-z0-9-]+\\}$", -1),
            ("see \\ref{s}", 10, "⌫⇥", "see \\ref{sec:a}", 15),
            ("", 0, "\\use⇥", "\\usepackage{}", 12),
            // list open: every Delete removes a character (no preview in the text to absorb it)
            ("\\usepackage{mat}", 15, "h⌫⌫⌫", "\\usepackage{m}", 13),
            ("\\usepackage{}", 12, "m⌫⌫⌫⌫", "\\usepacka", 9),
            // while the list is open nothing but the typed letters is in the text; Esc keeps them
            ("\\usepackage{}", 12, "math", "\\usepackage{math}", 16),
            ("\\usepackage{}", 12, "math⎋", "\\usepackage{math}", 16),
            ("\\usepackage{}", 12, "math↩", "\\usepackage{math\n}", 17),
        ]
        tv.labelProvider = { ["sec:a"] }
        var i = 0
        var failures = 0
        func key(_ code: UInt16) -> NSEvent {
            let ch: String = code == 48 ? "\t" : code == 36 ? "\r" : String(UnicodeScalar(NSDownArrowFunctionKey)!)
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                    context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code)!
        }
        var t = 0
        func check(_ start: String, _ expText: String, _ expCaret: Int, then: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let ok = expText.hasPrefix("re:")
                    ? tv.string.range(of: String(expText.dropFirst(3)), options: .regularExpression) != nil
                        && tv.selectedRange().location == (tv.string as NSString).length
                    : tv.string == expText && tv.selectedRange().location == expCaret
                if !ok { failures += 1 }
                print(ok ? "ok  " : "FAIL", start.debugDescription, "→", tv.string.debugDescription, "caret", tv.selectedRange().location, "sel", tv.selectedRange().length,
                      ok ? "" : "(expected \(expText.debugDescription) caret \(expCaret))")
                then()
            }
        }
        func nextTyped() {
            guard t < typed.count else { print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1) }
            let c = typed[t]; t += 1
            tv.string = c.0
            tv.setSelectedRange(NSRange(location: c.1, length: 0))
            // one key every 150 ms, like fast typing, then Tab; posted from another thread like real key events,
            // because the open completion list runs its own event loop
            let keys = c.2.map { $0 == "⇥" ? "\t" : $0 == "↩" ? "\r" : String($0) }
            let box = EventBox(keys.map { k in
                k == "\t" ? key(48) : k == "\r" ? key(36)
                    : k == "⎋" ? NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                    : k == "⌫" ? NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                  context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
                    : NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                       context: nil, characters: k, charactersIgnoringModifiers: k, isARepeat: false, keyCode: 0)!
            })
            Thread.detachNewThread {
                for e in box.events { Thread.sleep(forTimeInterval: 0.15); box.post(e) }
            }
            let events = keys
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(events.count) + 0.2) {
                // a case that ends on a letter leaves the list open: check, then close it with Esc
                // (Esc with no list open would open one)
                check("typed " + c.2, c.3, c.4) {
                    guard c.2.last?.isLetter == true else { nextTyped(); return }
                    let esc = EventBox([NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                         context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!])
                    Thread.detachNewThread { esc.post(esc.events[0]) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: nextTyped)
                }
            }
        }
        func next() {
            guard i < cases.count else { nextTyped(); return }
            let c = cases[i]; i += 1
            tv.string = c.0
            tv.setSelectedRange(NSRange(location: c.1, length: 0))
            for k in c.2 { NSApp.postEvent(key(k), atStart: false) }
            tv.complete(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let ok = tv.string == c.3 && tv.selectedRange().location == c.4
                if !ok { failures += 1 }
                print(ok ? "ok  " : "FAIL", c.0.debugDescription, "→", tv.string.debugDescription, "caret", tv.selectedRange().location,
                      ok ? "" : "(expected \(c.3.debugDescription) caret \(c.4))")
                next()
            }
        }
        next()
    }

    private static var pdfSearchDemoStarted = false

    /// QUIRE_DEMO=pdfsearch: the Find menu action, then a real ⌘F key press, then typing, with the PDF focused.
    private static func pdfSearchDemo(_ ws: Workspace) {
        setvbuf(stdout, nil, _IONBF, 0)
        guard let pdf = ws.pdfSearch.pdfView, let w = pdf.window else { print("pdfsearch: no PDF view"); exit(1) }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(pdf)
        let s = ws.pdfSearch
        func ev(_ chars: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: w.windowNumber,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            print("pdfsearch: active", NSApp.isActive, "key", NSApp.keyWindow === w, "PDF focused", w.firstResponder === pdf)
            if let editor = ws.editor {
                w.makeFirstResponder(editor)
                TextFinder.send(.showFindInterface)
                print("pdfsearch: 0. Find with the editor focused opens the editor's find bar:",
                      editor.enclosingScrollView?.isFindBarVisible ?? false, "and not the PDF bar:", !s.isVisible)
                editor.enclosingScrollView?.isFindBarVisible = false
                w.makeFirstResponder(pdf)
            }
            TextFinder.send(.showFindInterface)
            print("pdfsearch: 1. Find menu action opens the bar:", s.isVisible)
            s.close()
            w.makeFirstResponder(pdf)
            let box = EventBox([ev("f", 3, .command)])
            Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.3); box.post(box.events[0]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                print("pdfsearch: 2. real ⌘F key press opens the bar:", s.isVisible)
                let typing = EventBox("series".map { ev(String($0), 0) } + [ev("\r", 36)])
                Thread.detachNewThread { for e in typing.events { Thread.sleep(forTimeInterval: 0.2); typing.post(e) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    let page = s.pdfView?.currentSelection?.pages.first.flatMap { s.pdfView?.document?.index(for: $0) }
                    print("pdfsearch: 3. typed:", s.query.debugDescription, "status:", s.status,
                          "selected:", (s.pdfView?.currentSelection?.string ?? "nil").debugDescription, "page", page.map { $0 + 1 } ?? -1,
                          "highlighted:", s.pdfView?.highlightedSelections?.count ?? 0)
                    capture(tag: "search")
                    exit(0)
                }
            }
        }
    }

    /// QUIRE_DEMO=save: typing and autosaves must not typeset; ⌘S must, once.
    private static func saveDemo(_ ws: Workspace) {
        setvbuf(stdout, nil, _IONBF, 0)
        guard let tv = ws.editor, let w = tv.window, let doc = w.windowController?.document as? NSDocument else {
            print("save: no editor/document"); exit(1)
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.makeFirstResponder(tv)
        let start = ws.pdfVersion
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText("\n% typed\n", replacementRange: tv.selectedRange())
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            print("save: 1. typing alone typesets nothing:", ws.pdfVersion == start, "edited", doc.isDocumentEdited)
            doc.autosave(withImplicitCancellability: false) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                print("save: 2. autosave typesets nothing:", ws.pdfVersion == start, "edited", doc.isDocumentEdited)
                let cmdS = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                            windowNumber: w.windowNumber, context: nil, characters: "s",
                                            charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1)!
                let box = EventBox([cmdS])
                Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); box.post(box.events[0]) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    print("save: 3. ⌘S typesets once:", ws.pdfVersion == start + 1, "(\(ws.pdfVersion - start))", "edited", doc.isDocumentEdited)
                    let after = ws.pdfVersion
                    Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); box.post(box.events[0]) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        print("save: 4. ⌘S without changes typesets nothing:", ws.pdfVersion == after)
                        exit(0)
                    }
                }
            }
        }
    }

    static func demo(_ ws: Workspace) {
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "suggest" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { await suggestDemo(ws) } }
            return
        }
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "save" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { saveDemo(ws) }
            return
        }
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "pdfsearch" {
            guard !pdfSearchDemoStarted else { return }
            pdfSearchDemoStarted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { pdfSearchDemo(ws) }
            return
        }
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "reveal" {
            // same call a click on the error count makes
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { ws.revealFirstError() }
            return
        }
        guard ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "ai" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            ws.findings = [
                AIService.Finding(severity: .high, category: "Grammar", quote: "it's proof generalises",
                                  issue: "“it's” is a contraction of “it is”; the possessive is “its”.", suggestion: "its proof generalises"),
                AIService.Finding(severity: .medium, category: "LaTeX", quote: "$$ \\sum_{k=0}^{\\infty} x^k = \\frac{1}{1-x}. $$",
                                  issue: "$$…$$ is plain TeX and gives inconsistent spacing in LaTeX; use \\[…\\] or an equation environment.",
                                  suggestion: "\\[ \\sum_{k=0}^{\\infty} x^k = \\frac{1}{1-x}. \\]"),
                AIService.Finding(severity: .low, category: "Style", quote: "very very important result that is used alot",
                                  issue: "Repetition and a misspelling (“alot”); also informal.", suggestion: "fundamental result that is widely used"),
            ]
            ws.refreshMarks()
            if let e = ws.editor, let r = e.range(ofLine: 25) {
                e.setSelectedRange(r)
                ws.inline = Workspace.InlineEdit(range: r, original: (e.string as NSString).substring(with: r),
                                                 proposed: "As shown in Section~\\ref{sec:intro}, the derivative is straightforward to compute.",
                                                 instruction: "Improve", isStreaming: false)
                ws.refreshMarks()
            }
        }
    }

    static func capture(tag: String) {
        guard let dir else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, w) in NSApp.windows.enumerated() where w.isVisible {
            guard let view = w.contentView?.superview ?? w.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: dir.appendingPathComponent("window\(i)-\(tag).png"))
        }
    }

    /// QUIRE_DEMO=suggest: checks where suggestions may appear, then asks the on-device model for one.
    static func suggestDemo(_ ws: Workspace) async {
        setvbuf(stdout, nil, _IONBF, 0)
        func fits(_ t: String) -> Bool { Workspace.suggestionFits(t as NSString, at: (t as NSString).length) }
        let cases: [(String, Bool)] = [
            ("\\begin{document}\nThe result is ", true),
            ("\\begin{document}\nThe result is", false),             // mid-word
            ("\\begin{document}\nWe have $x + ", false),             // inline math
            ("\\begin{document}\nWe have $x$ and ", true),
            ("\\begin{document}\n\\begin{align}\n a &= b ", false),  // display math
            ("\\begin{document}\n\\begin{align} a \\end{align}\nSo we ", true),
            ("\\begin{document}\nfirst line\\\\[4pt]\nthen we ", true), // \\[4pt] is not math
            ("\\begin{document}\n\\[ x = ", false),
            ("\\begin{document}\n% a comment about ", false),
            ("\\documentclass{article}\n\\usepackage{amsmath} and ", false), // preamble
            ("\\begin{document}\nThis is done.", true),
        ]
        var ok = 0
        for (t, want) in cases {
            let got = fits(t)
            if got == want { ok += 1 } else { print("SUGGEST FAIL fits", t.debugDescription, "got", got) }
        }
        let cleaned = [
            AIService.cleanSuggestion("is linear. It also holds for", before: "The map "),
            AIService.cleanSuggestion("The map is linear.", before: "The map "),
            AIService.cleanSuggestion("so it is", before: "We are done,"),
            AIService.cleanSuggestion("the main result shows that the formula holds.", before: "In conclusion, the main result shows that "),
        ]
        print("SUGGEST fits \(ok)/\(cases.count) cleaned", cleaned)
        print("SUGGEST apple", AppleModel.status)
        let ollama = ProcessInfo.processInfo.environment["QUIRE_OLLAMA_MODEL"]
        let profile = ollama.map { ModelProfile(name: "Ollama", kind: .openAI, model: $0, baseURL: "http://localhost:11434/v1") }
            ?? ModelProfile(name: "Apple", kind: .apple)
        guard let editor = ws.editor, profile.isReady else { return }
        let ns = editor.string as NSString
        var loc = ns.range(of: "\\end{document}").location
        if loc == NSNotFound { loc = ns.length }
        // type a sentence start just before \end{document}
        editor.setSelectedRange(NSRange(location: loc, length: 0))
        editor.insertText("\nIn conclusion, the main result of this paper shows that ", replacementRange: editor.selectedRange())
        let at = editor.selectedRange().location
        let ns2 = editor.string as NSString
        let before = ns2.substring(to: at)
        let after = ns2.substring(from: at)
        let req = AIService.completionRequest(before: before, after: after, outline: ws.outline.map(\.title).joined(separator: "\n"),
                                              document: before + after, profile: profile)
        let t0 = Date()
        do {
            if ollama != nil { // first call loads the model; time the second one
                _ = try await LLM.complete(profile, req)
                print("SUGGEST warm-up", String(format: "%.2fs", Date().timeIntervalSince(t0)))
            }
            let t1 = Date()
            let raw = try await LLM.complete(profile, req)
            let s = AIService.cleanSuggestion(raw, before: before)
            print("SUGGEST time", String(format: "%.2fs", Date().timeIntervalSince(t1)))
            print("SUGGEST raw", raw.debugDescription, "clean", s.debugDescription, String(format: "%.2fs", Date().timeIntervalSince(t0)))
            editor.showGhost(s, at: at)
            print("SUGGEST ghost", editor.ghost.debugDescription)
            try? await Task.sleep(for: .seconds(4))
            _ = editor.acceptGhostWord()
            let n = editor.selectedRange().location
            print("SUGGEST after ⌥Tab:", (editor.string as NSString).substring(with: NSRange(location: at, length: n - at)).debugDescription,
                  "remaining", editor.ghost.debugDescription)
        } catch {
            print("SUGGEST error", error.localizedDescription)
        }
    }
}

/// Test helper: posts key events from a background thread (NSApplication.postEvent is safe on any thread).
nonisolated private final class EventBox: @unchecked Sendable {
    let events: [NSEvent]
    let app: AnyObject
    @MainActor init(_ events: [NSEvent]) { self.events = events; app = NSApp }
    nonisolated func post(_ e: NSEvent) {
        typealias Post = @convention(c) (AnyObject, Selector, NSEvent, Bool) -> Void
        let sel = NSSelectorFromString("postEvent:atStart:")
        guard let imp = class_getMethodImplementation(object_getClass(app), sel) else { return }
        unsafeBitCast(imp, to: Post.self)(app, sel, e, false)
    }
}
