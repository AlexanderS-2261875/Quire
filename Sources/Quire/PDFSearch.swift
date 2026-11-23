import SwiftUI
import PDFKit

/// Find in the typeset PDF: every match highlighted, the current one selected, next/previous,
/// and the search kept across re-typesetting.
@Observable
final class PDFSearch {
    weak var pdfView: SyncPDFView?
    var isVisible = false
    var focusToken = 0
    var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    private(set) var matches: [PDFSelection] = []
    private(set) var index = 0
    private var pending: Task<Void, Never>?

    var status: String {
        if query.isEmpty { return "" }
        return matches.isEmpty ? "No matches" : "\(index + 1) of \(matches.count)"
    }

    func open() {
        isVisible = true
        focusToken += 1
        if !query.isEmpty { run(keepIndex: true) }
    }

    func close() {
        isVisible = false
        pending?.cancel()
        pdfView?.highlightedSelections = nil
        pdfView?.window?.makeFirstResponder(pdfView)
    }

    func next() { step(+1) }
    func previous() { step(-1) }

    /// The PDF was replaced by a fresh typeset: search it again, staying near the same match.
    func documentReloaded() {
        guard isVisible, !query.isEmpty else { return }
        run(keepIndex: true)
    }

    private func scheduleSearch() {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            run(keepIndex: false)
        }
    }

    private func run(keepIndex: Bool) {
        guard let view = pdfView, let doc = view.document else { matches = []; return }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            matches = []
            view.highlightedSelections = nil
            view.clearSelection()
            return
        }
        let found = doc.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for s in found { s.color = NSColor.systemYellow.withAlphaComponent(0.5) }
        matches = found
        view.highlightedSelections = found.isEmpty ? nil : found
        if keepIndex { index = min(index, max(found.count - 1, 0)) } else { index = firstMatchFromVisiblePage() }
        show()
    }

    /// Start at the first match on or after the page being read, rather than at page 1.
    private func firstMatchFromVisiblePage() -> Int {
        guard let view = pdfView, let doc = view.document, let page = view.currentPage else { return 0 }
        let current = doc.index(for: page)
        return matches.firstIndex { m in m.pages.first.map { doc.index(for: $0) >= current } ?? false } ?? 0
    }

    private func step(_ delta: Int) {
        guard !matches.isEmpty else { return }
        index = (index + delta + matches.count) % matches.count
        show()
    }

    private func show() {
        guard let view = pdfView, matches.indices.contains(index) else { return }
        let sel = matches[index]
        view.setCurrentSelection(sel, animate: true)
        view.go(to: sel)
    }
}

struct PDFSearchBar: View {
    @Bindable var search: PDFSearch
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find in PDF", text: $search.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { search.next() }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    search.previous()
                    return .handled
                }
                .onExitCommand { search.close() }
            Text(search.status)
                .font(.caption.monospacedDigit())
                .foregroundStyle(search.matches.isEmpty ? .secondary : .primary)
                .fixedSize()
            Button { search.previous() } label: { Image(systemName: "chevron.up") }
                .help("Previous match (⇧⌘G)")
                .disabled(search.matches.isEmpty)
            Button { search.next() } label: { Image(systemName: "chevron.down") }
                .help("Next match (⌘G)")
                .disabled(search.matches.isEmpty)
            Button("Done") { search.close() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onAppear { focused = true }
        .onChange(of: search.focusToken) { focused = true }
    }
}
