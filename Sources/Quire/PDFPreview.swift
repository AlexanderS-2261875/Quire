import SwiftUI
import PDFKit

struct PDFPreview: NSViewRepresentable {
    let workspace: Workspace
    let url: URL?
    let version: Int
    let target: Workspace.PDFTarget?

    func makeNSView(context: Context) -> SyncPDFView {
        let v = SyncPDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.pageShadowsEnabled = true
        v.backgroundColor = .underPageBackgroundColor
        v.onCommandClick = { [weak workspace] page, x, y in workspace?.jumpFromPDF(page: page, x: x, y: y) }
        v.search = workspace.pdfSearch
        workspace.pdfSearch.pdfView = v
        return v
    }

    func updateNSView(_ v: SyncPDFView, context: Context) {
        if context.coordinator.version != version || context.coordinator.url != url {
            context.coordinator.version = version
            context.coordinator.url = url
            v.reload(url)
            workspace.pdfSearch.documentReloaded()
        }
        if let target, context.coordinator.target != target {
            context.coordinator.target = target
            v.flash(target.spot)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var version = -1; var url: URL?; var target: Workspace.PDFTarget? }
}

final class SyncPDFView: PDFView {
    var onCommandClick: ((Int, Double, Double) -> Void)?
    weak var search: PDFSearch?

    // ⌘F, ⌘G and ⇧⌘G from the Edit › Find menu, while the PDF has the focus
    override func performTextFinderAction(_ sender: Any?) {
        guard let search else { return }
        switch NSTextFinder.Action(rawValue: (sender as? NSMenuItem)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue) {
        case .nextMatch: search.isVisible ? search.next() : search.open()
        case .previousMatch: search.isVisible ? search.previous() : search.open()
        case .hideFindInterface: search.close()
        default: search.open()
        }
    }

    @objc func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }
    private var flashAnnotation: PDFAnnotation?

    /// Swaps in a freshly typeset PDF and keeps the reader where they were.
    func reload(_ url: URL?) {
        guard let url, let doc = PDFDocument(url: url) else { document = nil; return }
        let hadDoc = document != nil
        let dest = currentDestination
        let pageIndex = dest?.page.flatMap { document?.index(for: $0) } ?? 0
        let point = dest?.point ?? .zero
        let scale = scaleFactor
        let wasAuto = autoScales
        document = doc
        guard hadDoc else { return }
        if !wasAuto { scaleFactor = scale }
        if let page = doc.page(at: min(pageIndex, doc.pageCount - 1)) {
            go(to: PDFDestination(page: page, at: point))
        }
    }

    func flash(_ spot: SyncTeX.PDFSpot) {
        guard let page = document?.page(at: spot.page) else { return }
        let h = page.bounds(for: .mediaBox).height
        let rect = NSRect(x: spot.x - 4, y: h - spot.y - spot.height - 3, width: spot.width + 8, height: spot.height + 6)
        if let old = flashAnnotation { old.page?.removeAnnotation(old) }
        let a = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
        a.color = NSColor.systemYellow.withAlphaComponent(0.45)
        page.addAnnotation(a)
        flashAnnotation = a
        go(to: NSRect(x: rect.minX, y: rect.minY - 120, width: rect.width, height: rect.height + 240), on: page)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self, weak a] in
            guard let a, self?.flashAnnotation === a else { return }
            a.page?.removeAnnotation(a)
            self?.flashAnnotation = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let p = convert(event.locationInWindow, from: nil)
            if let page = page(for: p, nearest: true), let doc = document {
                let pt = convert(p, to: page)
                let h = page.bounds(for: .mediaBox).height
                onCommandClick?(doc.index(for: page), Double(pt.x), Double(h - pt.y))
                return
            }
        }
        super.mouseDown(with: event)
    }
}
