import SwiftUI
import AppKit

struct SourceEditor: NSViewRepresentable {
    @Binding var text: String
    let workspace: Workspace
    var fontSize: Double

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        lm.addTextContainer(container)

        let tv = LaTeXTextView(frame: .zero, textContainer: container)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.textContainerInset = NSSize(width: 14, height: 18)
        tv.backgroundColor = .textBackgroundColor
        tv.drawsBackground = true
        tv.insertionPointColor = .controlAccentColor
        tv.delegate = context.coordinator
        apply(fontSize: fontSize, to: tv)
        tv.string = text
        context.coordinator.rehighlight(tv)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = tv
        let ruler = LineNumberRuler(textView: tv)
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true

        workspace.attach(tv)
        context.coordinator.lastFontSize = fontSize
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? LaTeXTextView else { return }
        context.coordinator.parent = self
        if context.coordinator.lastFontSize != fontSize {
            context.coordinator.lastFontSize = fontSize
            apply(fontSize: fontSize, to: tv)
            context.coordinator.rehighlight(tv)
            scroll.verticalRulerView?.needsDisplay = true
        }
        if !context.coordinator.isEditing, tv.string != text {
            // the document was reverted by the system, e.g. after a change on disk
            context.coordinator.isReplacing = true
            workspace.show(text)
            context.coordinator.isReplacing = false
        }
    }

    private func apply(fontSize: Double, to tv: LaTeXTextView) {
        tv.editorFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.18
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: tv.editorFont, .paragraphStyle: para, .foregroundColor: NSColor.textColor]
        tv.textStorage?.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: tv.textStorage?.length ?? 0))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: SourceEditor
        var isEditing = false
        /// The text view is following the document, not the other way round.
        var isReplacing = false
        var lastFontSize = 0.0
        init(_ parent: SourceEditor) { self.parent = parent }

        func rehighlight(_ tv: LaTeXTextView) {
            guard let storage = tv.textStorage else { return }
            let bold = NSFont.monospacedSystemFont(ofSize: tv.editorFont.pointSize, weight: .semibold)
            Highlighter.apply(to: storage, font: tv.editorFont, bold: bold)
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? LaTeXTextView else { return }
            rehighlight(tv)
            if !isReplacing {
                isEditing = true
                parent.text = tv.string
                isEditing = false
            }
            tv.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            parent.workspace.textDidChange()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            parent.workspace.selectionDidChange()
        }
    }
}

/// Line numbers in the gutter; the current line is emphasised and lines with errors get a red dot.
final class LineNumberRuler: NSRulerView {
    weak var textView: LaTeXTextView?
    var errorLines: Set<Int> = [] { didSet { needsDisplay = true } }

    init(textView: LaTeXTextView) {
        self.textView = textView
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 46
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSView.boundsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(redraw),
                                               name: NSTextView.didChangeSelectionNotification, object: textView)
    }
    required init(coder: NSCoder) { fatalError() }

    @objc private func redraw() { needsDisplay = true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let ns = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)

        // line number of the first visible character
        var line = 1
        ns.enumerateSubstrings(in: NSRange(location: 0, length: chars.location), options: [.byLines, .substringNotRequired]) { _, _, _, _ in line += 1 }
        if chars.location > 0, ns.character(at: chars.location - 1) != 10 { line -= 1 }

        let font = NSFont.monospacedDigitSystemFont(ofSize: max(tv.editorFont.pointSize - 3, 9), weight: .regular)
        let current = tv.currentLine
        let y0 = convert(NSPoint.zero, from: tv).y
        var idx = chars.location
        func draw(_ n: Int, at frag: NSRect) {
            let isCurrent = n == current
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isCurrent ? NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .semibold) : font,
                .foregroundColor: isCurrent ? NSColor.labelColor : NSColor.tertiaryLabelColor]
            let s = "\(n)" as NSString
            let size = s.size(withAttributes: attrs)
            let y = y0 + frag.minY + tv.textContainerInset.height + (frag.height - size.height) / 2
            s.draw(at: NSPoint(x: ruleThickness - size.width - 10, y: y), withAttributes: attrs)
            if errorLines.contains(n) {
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5, y: y + size.height / 2 - 3, width: 6, height: 6)).fill()
            }
        }
        while idx <= NSMaxRange(chars) && idx < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: idx, length: 0))
            let g = lm.glyphIndexForCharacter(at: lineRange.location)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            draw(line, at: frag)
            line += 1
            idx = NSMaxRange(lineRange)
        }
        if ns.length == 0 || ns.character(at: ns.length - 1) == 10, lm.extraLineFragmentRect.height > 0,
           idx >= ns.length {
            draw(line, at: lm.extraLineFragmentRect)
        }
    }
}
