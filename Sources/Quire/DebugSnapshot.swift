import AppKit
import SwiftUI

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
        if ws.isCompiling { // the first typeset
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { saveDemo(ws) }
            return
        }
        let start = ws.pdfVersion
        tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0))
        tv.insertText("\n% typed\n", replacementRange: tv.selectedRange())
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            print("save: 1. typing alone typesets nothing:", ws.pdfVersion == start, "edited", doc.isDocumentEdited)
            doc.autosave(withImplicitCancellability: false) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                print("save: 2. autosave typesets nothing:", ws.pdfVersion == start, "edited", doc.isDocumentEdited)
                doc.save(nil) // what File › Save does; a key event gets lost when the window isn't in front
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                    print("save: 3. ⌘S typesets once:", ws.pdfVersion == start + 1, "(\(ws.pdfVersion - start))", "edited", doc.isDocumentEdited)
                    let after = ws.pdfVersion
                    doc.save(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                        print("save: 4. ⌘S without changes typesets nothing:", ws.pdfVersion == after)
                        exit(0)
                    }
                }
            }
        }
    }

    static func demo(_ ws: Workspace) {
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "disk" {
            guard !diskDemoStarted else { return }
            diskDemoStarted = true
            Task { await diskDemo(ws) }
            return
        }
        if ProcessInfo.processInfo.environment["QUIRE_DEMO"] == "ground" {
            Task { await groundDemo(ws) }
            return
        }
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

    private static var diskDemoStarted = false

    /// QUIRE_DEMO=disk: other processes change the opened file (use a copy!) while the author reads, types and saves.
    static func diskDemo(_ ws: Workspace) async {
        setvbuf(stdout, nil, _IONBF, 0)
        var ok = 0, bad = 0
        func check(_ name: String, _ pass: Bool, _ got: @autoclosure () -> Any = "") {
            print(pass ? "ok  " : "FAIL", name, pass ? "" : got())
            if pass { ok += 1 } else { bad += 1 }
        }
        func sleep(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

        // the merge itself, on random texts
        var rng = SystemRandomNumberGenerator()
        func line() -> String { (0..<Int.random(in: 0...6, using: &rng)).map { _ in ["de", "het", "aap", "x", "é", "👍", "\\a{b}"].randomElement()! }.joined(separator: " ") + ["\n", "\n", "\r\n"].randomElement()! }
        func change(_ t: [String]) -> [String] {
            var t = t
            for _ in 0..<Int.random(in: 0...4) {
                let i = Int.random(in: 0...t.count)
                switch Int.random(in: 0..<3) {
                case 0: t.insert(line(), at: i)
                case 1 where i < t.count: t.remove(at: i)
                default: if i < t.count { t[i] = line() }
                }
            }
            return t
        }
        var broken = 0, lost = 0
        for _ in 0..<4000 {
            let base = (0..<Int.random(in: 0...12)).map { _ in line() }
            let a = change(base).joined(), b = change(base).joined(), o = base.joined()
            let s = NSMutableString(string: o)
            for e in TextMerge.edits(from: o, to: a).reversed() { s.replaceCharacters(in: e.range, with: e.text) }
            if s as String != a { broken += 1 }
            _ = TextMerge.merge(base: o, mine: a, theirs: b)
            // separate halves must both survive, whole
            let head = base.map { "h" + $0 }, tail = base.map { "t" + $0 }
            let h2 = change(head), t2 = change(tail)
            let m = TextMerge.merge(base: (head + ["midden 1\n", "midden 2\n"] + tail).joined(), mine: (h2 + ["midden 1\n", "midden 2\n"] + tail).joined(),
                                    theirs: (head + ["midden 1\n", "midden 2\n"] + t2).joined())
            if m.text != (h2 + ["midden 1\n", "midden 2\n"] + t2).joined() || m.conflicts != 0 { lost += 1 }
        }
        check("4000 random edits and merges", broken == 0 && lost == 0, (broken, lost))
        let long = "Een lange alinea waarin de eerste zin staat. Daarna komt nog een tweede zin over iets anders. En een derde.\n"
        let m1 = TextMerge.merge(base: long, mine: long.replacingOccurrences(of: "eerste", with: "allereerste"), theirs: long.replacingOccurrences(of: "derde", with: "laatste"))
        check("same line, different words", m1.conflicts == 0 && m1.text.contains("allereerste") && m1.text.contains("laatste"), m1)
        let m2 = TextMerge.merge(base: long, mine: long.replacingOccurrences(of: "tweede", with: "mijn"), theirs: long.replacingOccurrences(of: "tweede", with: "hun"))
        check("same word", m2.conflicts == 1 && m2.text.contains("hun"), m2)
        let huge = (0..<20000).map { "regel \($0) met wat tekst\n" }.joined()
        let tt = Date(); _ = TextMerge.edits(from: huge, to: huge.replacingOccurrences(of: "77 met", with: "77 zonder"))
        print("20000 lines, 200 changes:", String(format: "%.0f ms", Date().timeIntervalSince(tt) * 1000))

        await sleep(4)
        guard let tv = ws.editor, let w = tv.window, let url = ws.fileURL, let doc = w.windowController?.document as? NSDocument else { print("no document"); return }
        func disk() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        func mtime() -> Date? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        /// Runs Python in another process; `t` is the file's text.
        func agent(_ code: String, inPlace: Bool = false) async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            let write = inPlace ? "open(f,'w').write(t)" : "open(f+'.tmp','w').write(t); os.replace(f+'.tmp',f)"
            p.arguments = ["-c", "import sys,os,time\nf=sys.argv[1]\nt=open(f).read()\n\(code)\n" + write, url.path]
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in p.terminationHandler = { _ in c.resume() }; try? p.run() }
        }
        func settled(_ test: () -> Bool) async -> Double {
            let t = Date()
            while !test(), Date().timeIntervalSince(t) < 5 { try? await Task.sleep(for: .milliseconds(10)) }
            return Date().timeIntervalSince(t)
        }
        func caretLine() -> String { let ns = tv.string as NSString; return ns.substring(with: ns.lineRange(for: tv.selectedRange())) }
        func type(_ s: String) { for c in s { tv.insertText(String(c), replacementRange: tv.selectedRange()) } }
        func at(_ s: String) -> NSRange { (tv.string as NSString).range(of: s) }

        // 1. reading: caret and scroll stay, nothing is written back
        tv.setSelectedRange(NSRange(location: at("MARK60").location + 3, length: 0))
        tv.scrollRangeToVisible(tv.selectedRange())
        await sleep(0.3)
        func caretY() -> CGFloat { tv.firstRect(forCharacterRange: tv.selectedRange(), actualRange: nil).minY }
        var pdf = ws.pdfVersion
        let y0 = caretY()
        await agent("t=t.replace('MARK10 ','MARK10 agent\\n\\nextra alinea\\n\\nnog een ').replace('MARK80','MARK80 ook')")
        let took = await settled { tv.string == disk() }
        check("1 replaced file shows up", tv.string == disk() && tv.string.contains("extra alinea"), tv.string.count)
        print("     after", String(format: "%.2fs", took))
        let written = mtime()
        check("1 caret stays in its line", caretLine().hasPrefix("MARK60"), caretLine())
        check("1 line doesn't jump", abs(caretY() - y0) < 1, caretY() - y0)
        capture(tag: "reload")
        await sleep(6)
        check("1 not marked edited", !doc.isDocumentEdited && !w.isDocumentEdited, (doc.isDocumentEdited, w.isDocumentEdited, doc.hasUnautosavedChanges))
        check("1 not written back", mtime() == written)
        check("1 typeset once", ws.pdfVersion == pdf + 1, ws.pdfVersion - pdf)

        // 2. written in place, slowly
        await agent("t=t.replace('MARK20','MARK20 traag')\nh=open(f,'w'); h.write(t[:200]); h.flush(); time.sleep(0.3)", inPlace: true)
        _ = await settled { tv.string == disk() }
        check("2 slow write in place", tv.string == disk() && tv.string.contains("MARK20 traag") && caretLine().hasPrefix("MARK60"), caretLine())

        // 3. unsaved typing elsewhere: both stay, and saving works without a question
        type("GETYPT ")
        await agent("t=t.replace('MARK30','MARK30 agent')")
        _ = await settled { tv.string.contains("MARK30 agent") }
        check("3 both changes kept", tv.string.contains("GETYPT") && tv.string.contains("MARK30 agent") && ws.diskConflict == nil)
        type("verder ")
        check("3 typing goes on in place", tv.string.contains("GETYPT verder "), caretLine())
        doc.save(nil)
        await sleep(1.5)
        check("3 saves without a dialog", w.attachedSheet == nil && NSApp.modalWindow == nil && disk() == tv.string && disk().contains("GETYPT verder") && disk().contains("MARK30 agent"),
              (w.attachedSheet as Any, NSApp.modalWindow as Any, disk() == tv.string))

        // 4. undo takes the agent's change back
        await agent("t=t.replace('MARK40','AGENT40')")
        _ = await settled { tv.string.contains("AGENT40") }
        await sleep(0.5)
        tv.undoManager?.undo()
        check("4 ⌘Z undoes the reload", tv.string.contains("MARK40") && !tv.string.contains("AGENT40"))
        tv.undoManager?.redo()
        doc.save(nil)
        await sleep(1.5)

        // 5. the same words: the file wins, mine is one click away
        let r = at("MARK50")
        tv.setSelectedRange(r)
        tv.insertText("MIJN50", replacementRange: r)
        await agent("t=t.replace('MARK50','HUN50')")
        _ = await settled { tv.string.contains("HUN50") }
        check("5 conflict shows theirs", tv.string.contains("HUN50") && !tv.string.contains("MIJN50") && ws.diskConflict?.count == 1, ws.diskConflict as Any)
        await sleep(0.5)
        capture(tag: "conflict")
        ws.keepMine()
        check("5 Use Mine", tv.string.contains("MIJN50") && !tv.string.contains("HUN50") && ws.diskConflict == nil)
        doc.save(nil)
        await sleep(1.5)
        check("5 saved mine", disk().contains("MIJN50") && w.attachedSheet == nil)

        // 6. an agent making many edits, the last one undoing the one before
        pdf = ws.pdfVersion
        for i in 0..<12 { await agent("t=t.replace('MARK70','MARK70 \(i)')") }
        await agent("t=t.replace('MARK71','weg')"); await sleep(0.4); await agent("t=t.replace('weg','MARK71')")
        _ = await settled { tv.string == disk() }
        await sleep(3)
        check("6 many quick edits", tv.string == disk() && tv.string.contains("MARK70 11 10") && tv.string.contains("MARK71"))
        check("6 few typesets", (1...3).contains(ws.pdfVersion - pdf), ws.pdfVersion - pdf)

        // 7. typing and saving non-stop while an agent edits: nobody's work is lost
        tv.setSelectedRange(NSRange(location: at("MARK65").location, length: 0))
        var typed = ""
        for i in 0..<60 {
            let s = "w\(i) "
            type(s); typed += s
            if i % 10 == 4 { doc.save(nil) }
            if i % 15 == 7 { await agent("t=t.replace('MARK8\(i / 15)','MARK8\(i / 15) tijdens')") }
            try? await Task.sleep(for: .milliseconds(40))
        }
        await sleep(0.5)
        doc.save(nil)
        await sleep(2)
        check("7 typing stays whole", tv.string.contains(typed + "MARK65"), caretLine())
        check("7 agent's edits stay", (0..<4).allSatisfy { tv.string.contains("MARK8\($0) tijdens") } && disk() == tv.string && w.attachedSheet == nil,
              ((0..<4).map { tv.string.contains("MARK8\($0) tijdens") }, disk() == tv.string, w.attachedSheet as Any))

        // 8. a chapter changes: the PDF follows
        pdf = ws.pdfVersion
        try? "Nieuwe tekst van de agent.\n".write(to: url.deletingLastPathComponent().appendingPathComponent("deel/hoofdstuk.tex"), atomically: true, encoding: .utf8)
        await sleep(4)
        check("8 chapter typesets", ws.pdfVersion == pdf + 1, ws.pdfVersion - pdf)
        // 9. other files in the folder don't
        try? "x".write(to: url.deletingLastPathComponent().appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        await sleep(2.5)
        check("9 unrelated file doesn't", ws.pdfVersion == pdf + 1)
        print("DISK", ok, "ok", bad, "failed")
        print("GROUND DONE")
    }

    /// QUIRE_DEMO=ground: style, sources and checks on the open document, with the real writing and review models.
    /// QUIRE_ASK is the writing instruction. Set QUIRE_DATA_DIR too, so the author's own samples stay out of it.
    static func groundDemo(_ ws: Workspace) async {
        setvbuf(stdout, nil, _IONBF, 0)
        var ok = 0, bad = 0
        func check(_ name: String, _ pass: Bool, _ got: @autoclosure () -> Any = "") {
            if pass { ok += 1 } else { bad += 1; print("FAIL", name, got()) }
        }
        func tells(_ s: String, known: String = "") -> [String] { AITells.find(in: s, known: known).map(\.phrase) }
        check("en", tells("It is important to note that caching plays a crucial role in speed.").count == 2, tells("It is important to note that caching plays a crucial role in speed."))
        check("nl", tells("Caching speelt een cruciale rol en is niet alleen snel, maar ook goedkoop.").count == 2)
        check("clean", tells("We sort the array first. The loop then runs $n$ times, so the cost is linear.").isEmpty)
        check("math", tells("$delve$ \\[ utilize \\] % leverage\n\\label{showcase} fine").isEmpty)
        check("known", tells("We leverage it.", known: "I leverage things.").isEmpty)
        check("one moreover", tells("Moreover, this holds.").isEmpty)
        check("calc", Calculator.evaluate("2+3*4^2/(1-3)") == -22 && Calculator.evaluate("-2^2") == -4 && Calculator.evaluate("sqrt(2") == nil
              && Calculator.evaluate("factorial(5)") == 120 && Calculator.evaluate("2^3^2") == 512 && Calculator.evaluate("") == nil)
        check("cites", FactCheck.problems(in: "\\cite{a,b} \\ref{x} 1987 and 12,5", original: "", known: "12.5", citations: ["a"], labels: []).count == 3)
        check("rounding", FactCheck.problems(in: "2,4 and 2.5 and 38", original: "", known: "2.438502674 37.6", citations: [], labels: []).count == 1)
        let sp = Research.splitSources("Text.\n%%SOURCES: 1, 3\n")
        check("split", sp.text == "Text." && sp.used == [1, 3], sp)
        check("chunks", SourceReader.chunks(String(repeating: "word ", count: 2000)).allSatisfy { $0.text.count <= 1400 })
        let big = SearchIndex((0..<20000).map { "passage \($0) about sorting networks and topic\($0 % 977) in memory" })
        let t = Date(); _ = big.search("sorting topic55 memory networks", limit: 5)
        print("search in 20000 passages", String(format: "%.1f ms", Date().timeIntervalSince(t) * 1000))
        // style: learn from samples given in QUIRE_SAMPLES, then compare the same request without and with it
        if let files = ProcessInfo.processInfo.environment["QUIRE_SAMPLES"], !files.isEmpty, let p = ModelStore.shared.profile(for: .write) {
            let me = WritingStyle.shared
            await me.add(files: files.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
            print("SAMPLES", me.samples.map { "\($0.name): \($0.paragraphs.count) paragraphs, \($0.words) words" }, me.error ?? "")
            await me.learn(with: p)
            print("GUIDE", me.error ?? "", "\n" + me.guide)
        }
        let stock = "Sorting plays a crucial role in computing \\cite{a}. It is important to note that quicksort needs $n \\log n$ steps on average, showcasing the power of recursion."
        if let p = ModelStore.shared.profile(for: .write) {
            let r = (try? await LLM.complete(p, WritingStyle.reviseRequest(stock, tells: tells(stock).isEmpty ? [] : AITells.find(in: stock), style: ""))) ?? "error"
            print("REVISED", WritingStyle.shared.improves(AIService.stripFences(r), over: stock), r)
        }
        check("check line", Research.tidyChecks("A b. % CHECK: x") == "A b.\n% CHECK: x\n" && Research.tidyChecks("% CHECK: x\nA") == "% CHECK: x\nA")
        if let p = ModelStore.shared.profile(for: .complete) {
            let src = ["On an array of 2048 elements the Veldhoven sorter needs 37.4 microseconds. Quicksort needs 91.2 microseconds on the same input."]
            let t = Date()
            for (c, want) in [("Quicksort heeft 37,4 microseconden nodig, terwijl de Veldhoven-sorteerder 91,2 microseconden gebruikt.", Research.Verdict.contradicted),
                              ("De Veldhoven-sorteerder heeft 37,4 microseconden nodig en quicksort 91,2.", .supported),
                              ("De Veldhoven-sorteerder is ongeveer 2,4 keer sneller dan quicksort.", .supported),
                              ("Quicksort is sneller dan de Veldhoven-sorteerder.", .contradicted),
                              ("De sorteerder gebruikt 8192 bytes geheugen.", .notFound)] {
                let v = await Research.judge(c, passages: src, profile: p)
                check("judge " + c, v == want, v)
            }
            print("JUDGE 5 claims", String(format: "%.1fs", Date().timeIntervalSince(t)))
        }
        let apple = ModelProfile(name: "Apple", kind: .apple)
        if apple.isReady {
            let filler = String(repeating: "De sorteerder verdeelt de invoer in blokken en voegt die samen. ", count: 200)
            let ev = [Evidence(id: 1, title: "x.pdf, p. 1", text: String(filler.prefix(1400)))]
            do {
                let r = try await LLM.complete(apple, AIService.editRequest(instruction: "Continue writing.", selection: "", before: String(filler.prefix(1800)),
                    after: String(filler.prefix(400)), documentOutline: "A · B", style: WritingStyle.shared.prompt(for: "", small: true), facts: Research.prompt(ev, chat: false)))
                print("APPLE full prompt ok", r.count)
            } catch { print("APPLE", error.localizedDescription) }
        }
        print("CHECKS", ok, "ok", bad, "failed")

        await ws.library.ready()
        print("SOURCES", ws.library.items.map { "\($0.url.lastPathComponent):\($0.passages)" })
        guard let editor = ws.editor, let ask = ProcessInfo.processInfo.environment["QUIRE_ASK"] else { return }
        let end = (editor.string as NSString).range(of: "\\end{document}").location
        for lookUp in [false, true] {
            editor.setSelectedRange(NSRange(location: end - 1, length: 0))
            let t0 = Date()
            ws.runInline(ask, lookUp: lookUp)
            var last = ""
            while ws.inline?.isStreaming == true {
                if let s = ws.inline?.status, s != last { last = s; print("  ·", s) }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard let i = ws.inline else { return }
            print("\nWRITE lookUp=\(lookUp)", String(format: "%.1fs", Date().timeIntervalSince(t0)), "error:", i.error ?? "none")
            print(i.proposed)
            print("evidence", i.evidence.map { "[\($0.id)] \($0.title)" }, "used", i.used.map { $0.sorted().description } ?? "unsaid")
            print("problems", i.problems, "rewritten", i.removedTells, "left", i.remainingTells, "\n")
            try? await Task.sleep(for: .milliseconds(600))
            capture(tag: "card-\(lookUp)")
        }
        ws.discardInline()
        if UserDefaults.standard.bool(forKey: "autocomplete") {
            for typed in ["De Veldhoven-sorteerder heeft voor 2048 elementen ", "Quicksort heeft op dezelfde invoer ", "Het extra geheugen is gelijk aan "] {
                editor.setSelectedRange(NSRange(location: end - 1, length: 0))
                editor.insertText(typed, replacementRange: editor.selectedRange())
                let t0 = Date()
                while editor.ghost == nil, Date().timeIntervalSince(t0) < 8 { try? await Task.sleep(for: .milliseconds(50)) }
                print("GHOST", typed, "→", editor.ghost ?? "(none)", String(format: "%.1fs", Date().timeIntervalSince(t0)))
                editor.undoManager?.undo()
            }
        }
        for p in (try? await PaperLookup.search("Attention is all you need Vaswani")) ?? [] { print("PAPER", p.text.prefix(160)) }
        let w = NSWindow(contentViewController: NSHostingController(rootView: WritingSettings().frame(width: 760, height: 600)))
        w.isReleasedWhenClosed = false
        w.orderFront(nil)
        for f in AIService.reviewFoci where f.needs != .nothing {
            ws.reviewFocus = f
            ws.runReview()
            while ws.isReviewing { try? await Task.sleep(for: .milliseconds(100)) }
            print("REVIEW", f.title, ws.reviewError ?? "")
            for x in ws.findings { print(" - [\(x.severity)] \(x.quote.prefix(110)) | \(x.issue) | → \(x.suggestion.prefix(140))", ws.range(of: x) == nil ? "NOT LOCATED" : "") }
        }
        ws.sendChat("Hoeveel geheugen gebruikt de Veldhoven-sorteerder, en wie bedacht hem?")
        while ws.isChatting { try? await Task.sleep(for: .milliseconds(100)) }
        print("CHAT", ws.chat.last?.turn.text ?? "", ws.chat.last?.error ?? "")
        capture(tag: "end")
        print("GROUND DONE")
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
