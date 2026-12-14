import AppKit

/// The source editor: an NSTextView (TextKit 1) that knows a bit of LaTeX.
/// Auto-pairs braces and `$`, closes environments, completes commands, labels and citations,
/// and shows AI autocomplete as ghost text (Tab accepts, Esc dismisses).
final class LaTeXTextView: NSTextView {
    var editorFont = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    var onEscape: (() -> Bool)?
    /// Labels and bibliography keys to offer inside \ref{…} and \cite{…}.
    var labelProvider: (() -> [String])?
    var citationProvider: (() -> [String])?

    // MARK: Ghost text

    private let ghostLabel: NSTextField = {
        let f = NSTextField(labelWithString: "")
        f.textColor = .tertiaryLabelColor
        f.isHidden = true
        f.lineBreakMode = .byTruncatingTail
        return f
    }()
    private(set) var ghost: String?
    private var ghostLocation = 0

    func showGhost(_ text: String, at location: Int) {
        let t = text.replacingOccurrences(of: "\r", with: "")
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selectedRange().length == 0, selectedRange().location == location else { return }
        ghost = t
        ghostLocation = location
        layoutGhost()
    }

    func clearGhost() {
        ghost = nil
        ghostLabel.isHidden = true
    }

    private func layoutGhost() {
        guard let ghost, let lm = layoutManager, let tc = textContainer else { ghostLabel.isHidden = true; return }
        if ghostLabel.superview == nil { addSubview(ghostLabel) }
        let first = ghost.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let more = ghost.contains("\n")
        ghostLabel.font = editorFont
        ghostLabel.stringValue = first + (more ? "  ⏎…" : "")
        let caret: NSRect
        if ghostLocation >= (string as NSString).length {
            caret = lm.extraLineFragmentRect.width > 0 ? lm.extraLineFragmentRect
                : lm.boundingRect(forGlyphRange: NSRange(location: max(lm.numberOfGlyphs - 1, 0), length: 1), in: tc)
                    .offsetBy(dx: editorFont.maximumAdvancement.width, dy: 0)
        } else {
            let g = lm.glyphIndexForCharacter(at: ghostLocation)
            caret = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 0), in: tc)
        }
        let origin = NSPoint(x: caret.minX + textContainerOrigin.x, y: caret.minY + textContainerOrigin.y)
        let width = max(80, bounds.width - origin.x - 12)
        ghostLabel.frame = NSRect(x: origin.x - 2, y: origin.y + 1, width: width, height: caret.height)
        ghostLabel.isHidden = false
    }

    func acceptGhost() -> Bool {
        guard let g = ghost else { return false }
        clearGhost()
        insertText(g, replacementRange: selectedRange())
        return true
    }

    /// Accepts only the next word of the suggestion (⌥Tab).
    func acceptGhostWord() -> Bool {
        guard let g = ghost else { return false }
        let lead = g.prefix { $0 == " " || $0 == "\n" }
        let word = g.dropFirst(lead.count).prefix { $0 != " " && $0 != "\n" }
        let take = String(lead + word)
        let rest = String(g.dropFirst(take.count))
        clearGhost()
        insertText(take, replacementRange: selectedRange())
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ghost = rest
            ghostLocation = selectedRange().location
            layoutGhost()
        }
        return true
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if event.keyCode == 48, mods.isEmpty, acceptGhost() { return } // Tab
        if event.keyCode == 48, mods == .option, acceptGhostWord() { return } // ⌥Tab
        if event.keyCode == 53 { // Esc
            if ghost != nil { clearGhost(); return }
            if onEscape?() == true { return }
        }
        super.keyDown(with: event)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if ghost != nil, selectedRange() != NSRange(location: ghostLocation, length: 0) { clearGhost() }
    }

    private static let pairs: [String: String] = ["{": "}", "[": "]", "$": "$"]
    private static let closers: Set<String> = ["}", "]", ")", "$"]

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        guard let s = insertString as? String else { return super.insertText(insertString, replacementRange: replacementRange) }
        let ns = string as NSString
        let sel = selectedRange()

        // typing the next character of the ghost text keeps the rest of it
        if let g = ghost, s.count == 1, g.hasPrefix(s), sel.length == 0 {
            super.insertText(s, replacementRange: replacementRange)
            let rest = String(g.dropFirst())
            if rest.isEmpty { clearGhost() } else { ghost = rest; ghostLocation = selectedRange().location; layoutGhost() }
            return
        }
        clearGhost()

        let prev = sel.location > 0 ? ns.substring(with: NSRange(location: sel.location - 1, length: 1)) : ""
        let next = sel.location < ns.length ? ns.substring(with: NSRange(location: sel.location, length: 1)) : ""

        // step over a closer we inserted ourselves
        if sel.length == 0, Self.closers.contains(s), next == s, s != "$" || prev != "\\" {
            setSelectedRange(NSRange(location: sel.location + 1, length: 0))
            return
        }
        // wrap a selection, or auto-close an opener
        if let close = Self.pairs[s], prev != "\\" {
            if sel.length > 0 {
                let inner = ns.substring(with: sel)
                super.insertText(s + inner + close, replacementRange: sel)
                setSelectedRange(NSRange(location: sel.location + 1, length: (inner as NSString).length))
                return
            }
            let nextIsWordish = next.rangeOfCharacter(from: .alphanumerics) != nil
            if !nextIsWordish {
                super.insertText(s + close, replacementRange: replacementRange)
                setSelectedRange(NSRange(location: sel.location + 1, length: 0))
                if s == "{" { offerCompletion() }
                return
            }
        }
        super.insertText(s, replacementRange: replacementRange)

        if s.count == 1, s.first!.isLetter { offerCompletion() }
    }

    /// Opens the completion list while typing a command, or inside \ref{, \cite{, \begin{.
    /// Inside an argument (\\usepackage{…}, \\ref{…}, \\begin{…}) the list opens even when it is empty;
    /// for a \\command it waits for two letters, so plain typing isn't interrupted.
    private func offerCompletion() {
        let r = rangeForUserCompletion
        guard r.location != NSNotFound, r.length >= (completionContext(for: r) == .command ? 2 : 0) else { return }
        let words = completions(forPartialWordRange: r, indexOfSelectedItem: nil) ?? []
        let typed = (string as NSString).substring(with: r)
        if !words.isEmpty, !(words.count == 1 && words[0] == typed) {
            DispatchQueue.main.async { [weak self] in self?.complete(nil) }
        }
    }

    override func deleteBackward(_ sender: Any?) {
        clearGhost()
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length == 0, sel.location > 0, sel.location < ns.length {
            let prev = ns.substring(with: NSRange(location: sel.location - 1, length: 1))
            let next = ns.substring(with: NSRange(location: sel.location, length: 1))
            if let close = Self.pairs[prev], close == next {
                insertText("", replacementRange: NSRange(location: sel.location - 1, length: 2))
                return
            }
        }
        super.deleteBackward(sender)
        // Emptying an argument ({…}) brings the list back. Not when the delete only removed a selection
        // (e.g. the suggestion preview), and not while letters are left, or Delete would keep re-adding it.
        if sel.length == 0 {
            let r = rangeForUserCompletion
            if r.location != NSNotFound, r.length == 0, completionContext(for: r) != .command { offerCompletion() }
        }
    }

    override func insertNewline(_ sender: Any?) {
        clearGhost()
        let ns = string as NSString
        let sel = selectedRange()
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let line = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        let indent = String(line.prefix { $0 == " " || $0 == "\t" })

        // \begin{env} ⏎  →  indented body and \end{env}
        if let m = line.range(of: #"\\begin\{([^}]+)\}[^\\]*$"#, options: .regularExpression) {
            let env = line[m].dropFirst(7).prefix { $0 != "}" }
            let after = ns.substring(from: sel.location)
            let opens = after.components(separatedBy: "\\begin{\(env)}").count - 1
            let closes = after.components(separatedBy: "\\end{\(env)}").count - 1
            if closes <= opens {
                let body = "\n" + indent + "  "
                insertText(body + "\n" + indent + "\\end{\(env)}", replacementRange: sel)
                setSelectedRange(NSRange(location: sel.location + (body as NSString).length, length: 0))
                return
            }
            insertText("\n" + indent + "  ", replacementRange: sel)
            return
        }
        // continue lists
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed == "\\item" {
            // empty item: remove it
            insertText("", replacementRange: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
            return
        }
        if trimmed.hasPrefix("\\item") {
            insertText("\n" + indent + "\\item ", replacementRange: sel)
            return
        }
        insertText("\n" + indent, replacementRange: sel)
    }

    override func insertTab(_ sender: Any?) {
        if acceptGhost() { return }
        insertText("  ", replacementRange: selectedRange())
    }

    // MARK: Completion

    /// What the user is completing: a command after `\`, or an argument of \ref, \cite, \begin, \usepackage.
    private enum CompletionContext { case command, environment, label, citation, package }

    private func completionContext(for range: NSRange) -> CompletionContext? {
        let ns = string as NSString
        guard range.location != NSNotFound else { return nil }
        if range.location > 0, ns.character(at: range.location - 1) == 92 { return .command } // backslash
        let head = ns.substring(to: range.location)
        guard head.hasSuffix("{") || head.range(of: #"\{[^{}]*,\s*$"#, options: .regularExpression) != nil,
              let cmdRange = head.range(of: #"\\([a-zA-Z]+)\*?(\[[^\]]*\])?\{[^{}]*$"#, options: .regularExpression)
        else { return nil }
        let cmd = head[cmdRange].dropFirst().prefix { $0.isLetter }
        switch cmd {
        case "begin", "end": return .environment
        case "ref", "eqref", "pageref", "autoref", "cref", "Cref", "vref", "nameref": return .label
        case "cite", "citep", "citet", "parencite", "textcite", "autocite", "footcite", "nocite": return .citation
        case "usepackage", "RequirePackage": return .package
        default: return nil
        }
    }

    override var rangeForUserCompletion: NSRange {
        let ns = string as NSString
        let caret = selectedRange().location
        var start = caret
        while start > 0 {
            let c = ns.character(at: start - 1)
            let isWord = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 64 || c == 42
                || (c >= 48 && c <= 57) || c == 58 || c == 45 || c == 95 // letters @ * digits : - _
            if !isWord { break }
            start -= 1
        }
        let r = NSRange(location: start, length: caret - start)
        return completionContext(for: r) == nil ? NSRange(location: NSNotFound, length: 0) : r
    }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String]? {
        guard let ctx = completionContext(for: charRange) else { return nil }
        let partial = (string as NSString).substring(with: charRange)
        let pool: [String]
        switch ctx {
        case .command: pool = LaTeXVocabulary.commands + (labelProvider == nil ? [] : userCommands())
        case .environment: pool = LaTeXVocabulary.environments
        case .label: pool = labelProvider?() ?? []
        case .citation: pool = citationProvider?() ?? []
        case .package: pool = LaTeXVocabulary.packages
        }
        var seen = Set<String>()
        let hits = pool.filter { $0.hasPrefix(partial) && seen.insert($0).inserted }
        index?.pointee = hits.isEmpty ? -1 : 0
        return Array(hits.prefix(60))
    }

    /// Commands defined in this document with \newcommand.
    private func userCommands() -> [String] {
        let re = try! NSRegularExpression(pattern: #"\\(?:re)?newcommand\*?\{?\\([a-zA-Z]+)\}?(?:\[(\d)\])?"#)
        let s = string
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            guard let r = Range(m.range(at: 1), in: s) else { return nil }
            let n = Range(m.range(at: 2), in: s).flatMap { Int(s[$0]) } ?? 0
            return String(s[r]) + String(repeating: "{}", count: n)
        }
    }

    /// The name part of a completion entry: `frac{}{}` → `frac`, `includegraphics[…]{}` → `includegraphics`.
    private func completionName(_ word: String, _ ctx: CompletionContext?) -> String {
        guard ctx == .command else { return word }
        return String(word.prefix { $0.isLetter || $0 == "*" || $0 == "@" })
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        let ctx = completionContext(for: charRange)
        let name = completionName(word, ctx)
        // Only Tab puts a suggestion in the text. AppKit would otherwise preview the highlighted entry in the
        // text while the list is open, and keep it on Return or a click elsewhere; hand it back what was typed.
        let accept = flag && movement == NSTabTextMovement
        if !accept {
            let typed = NSMaxRange(charRange) <= (string as NSString).length ? (string as NSString).substring(with: charRange) : ""
            super.insertCompletion(typed, forPartialWordRange: charRange, movement: movement, isFinal: flag)
            // Return closes the list and still starts a new line
            if flag, movement == NSReturnTextMovement { DispatchQueue.main.async { [weak self] in self?.insertNewline(nil) } }
            return
        }
        super.insertCompletion(name, forPartialWordRange: charRange, movement: movement, isFinal: flag)

        let ns = string as NSString
        let end = charRange.location + (name as NSString).length
        guard end <= ns.length, ns.substring(with: NSRange(location: charRange.location, length: (name as NSString).length)) == name
        else { return }
        let after = ns.substring(from: end)
        let head = ns.substring(to: charRange.location)

        switch ctx {
        case .command:
            // add the snippet's arguments and put the caret in the first one
            let suffix = String(word.dropFirst(name.count))
            guard !suffix.isEmpty else { return }
            insertText(suffix, replacementRange: NSRange(location: end, length: 0))
            if let r = suffix.range(of: "{}") {
                let offset = (String(suffix[..<r.lowerBound]) as NSString).length + 1
                setSelectedRange(NSRange(location: end + offset, length: 0))
            }
        case .environment where head.hasSuffix("\\begin{"):
            // \begin{env → \begin{env}⏎  |⏎\end{env}
            let lineStart = ns.lineRange(for: NSRange(location: charRange.location, length: 0)).location
            let indent = String(ns.substring(with: NSRange(location: lineStart, length: charRange.location - lineStart))
                .prefix { $0 == " " || $0 == "\t" })
            let hasBrace = after.hasPrefix("}")
            let rest = "}\n" + indent + "  \n" + indent + "\\end{\(name)}"
            insertText(rest, replacementRange: NSRange(location: end, length: hasBrace ? 1 : 0))
            setSelectedRange(NSRange(location: end + 2 + (indent as NSString).length + 2, length: 0))
        default:
            // labels, citations, packages, \end{…}: close the argument and step past it
            if after.hasPrefix("}") {
                setSelectedRange(NSRange(location: end + 1, length: 0))
            } else {
                insertText("}", replacementRange: NSRange(location: end, length: 0))
            }
        }
    }

    // MARK: Editing helpers (undoable)

    func replace(_ range: NSRange, with text: String, select: Bool = false) {
        guard NSMaxRange(range) <= (string as NSString).length else { return }
        if shouldChangeText(in: range, replacementString: text) {
            textStorage?.replaceCharacters(in: range, with: text)
            didChangeText()
            let r = NSRange(location: range.location, length: (text as NSString).length)
            setSelectedRange(select ? r : NSRange(location: NSMaxRange(r), length: 0))
            scrollRangeToVisible(r)
        }
    }

    func wrapSelection(_ prefix: String, _ suffix: String) {
        let sel = selectedRange()
        let inner = (string as NSString).substring(with: sel)
        replace(sel, with: prefix + inner + suffix)
        setSelectedRange(NSRange(location: sel.location + (prefix as NSString).length, length: (inner as NSString).length))
    }

    func toggleComment() {
        let ns = string as NSString
        let lines = ns.lineRange(for: selectedRange())
        let block = ns.substring(with: lines)
        var parts = block.components(separatedBy: "\n")
        let trailing = parts.last == "" ? parts.removeLast() : nil
        let allCommented = parts.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%") || $0.trimmingCharacters(in: .whitespaces).isEmpty }
        parts = parts.map { line in
            if allCommented {
                guard let r = line.range(of: #"%\s?"#, options: .regularExpression) else { return line }
                return line.replacingCharacters(in: r, with: "")
            }
            return line.isEmpty ? line : "% " + line
        }
        if trailing != nil { parts.append("") }
        replace(lines, with: parts.joined(separator: "\n"), select: true)
    }

    var currentLine: Int {
        let ns = string as NSString
        let loc = min(selectedRange().location, ns.length)
        var line = 1
        ns.enumerateSubstrings(in: NSRange(location: 0, length: loc), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        if loc > 0, ns.character(at: loc - 1) != 10 { line -= 1 }
        return max(line, 1)
    }

    func range(ofLine line: Int) -> NSRange? {
        let ns = string as NSString
        var current = 1
        var found: NSRange?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, r, _, stop in
            if current == line { found = r; stop.pointee = true }
            current += 1
        }
        if found == nil, line == current { found = NSRange(location: ns.length, length: 0) }
        return found
    }

    func goTo(line: Int, flash: Bool = true) {
        guard let r = range(ofLine: line) else { return }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: r.location, length: 0))
        scrollRangeToVisible(r)
        if flash, r.length > 0 { showFindIndicator(for: r) }
    }

    // MARK: Highlights for review findings

    func setMarks(_ ranges: [(NSRange, NSColor)]) {
        guard let lm = layoutManager else { return }
        let full = NSRange(location: 0, length: (string as NSString).length)
        lm.removeTemporaryAttribute(.underlineStyle, forCharacterRange: full)
        lm.removeTemporaryAttribute(.underlineColor, forCharacterRange: full)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        for (r, color) in ranges where NSMaxRange(r) <= full.length {
            lm.addTemporaryAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                                       .underlineColor: color,
                                       .backgroundColor: color.withAlphaComponent(0.1)], forCharacterRange: r)
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        if ghost != nil { layoutGhost() }
    }
}
