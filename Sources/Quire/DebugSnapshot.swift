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

    static func demo(_ ws: Workspace) {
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
}
