import SwiftUI
import AppKit

struct EditorView: View {
    @Binding var document: TeXDocument
    let fileURL: URL?
    @State private var ws: Workspace
    @AppStorage("fontSize") private var fontSize = 14.0
    @AppStorage("showPreview") private var showPreview = true
    @AppStorage("showAI") private var showAI = true
    @Environment(\.openWindow) private var openWindow

    init(document: Binding<TeXDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        _ws = State(initialValue: Workspace(fileURL: fileURL))
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                SourceEditor(text: $document.text, workspace: ws, fontSize: fontSize)
                    .overlay(alignment: .top) {
                        if ws.showInlineBar && ws.inline == nil {
                            InlineAIBar(ws: ws).frame(maxWidth: 680).padding(14)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .overlay(alignment: .top) {
                        if let c = ws.diskConflict {
                            DiskConflictBar(ws: ws, conflict: c).frame(maxWidth: 680).padding(14)
                                .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy(duration: 0.22), value: ws.diskConflict == nil)
                    .overlay(alignment: .bottom) {
                        if let edit = ws.inline {
                            InlineEditCard(ws: ws, edit: edit).frame(maxWidth: 760).padding(14)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy(duration: 0.22), value: ws.showInlineBar)
                    .animation(.snappy(duration: 0.22), value: ws.inline == nil)
                IssuesBar(ws: ws)
            }
            .frame(minWidth: 380, idealWidth: 640)
            .background(ThickSplitDivider())

            if showPreview {
                PreviewPane(ws: ws).frame(minWidth: 300, idealWidth: 560)
            }
        }
        .inspector(isPresented: $showAI) {
            AIPanel(ws: ws).inspectorColumnWidth(min: 300, ideal: 360, max: 560)
        }
        .toolbar { toolbar }
        .navigationSubtitle(subtitle)
        .focusedSceneValue(\.workspace, ws)
        .onChange(of: fileURL) {
            ws.fileURL = fileURL
            ws.fileMoved()
            ws.library.open(for: fileURL)
            if let fileURL { RecentStore.shared.note(fileURL) }
            ws.compile()
        }
        .onAppear {
            ws.resumeWatching()
            if let fileURL { RecentStore.shared.note(fileURL) }
            Welcome.open = { [openWindow] in openWindow(id: Welcome.id) }
        }
        // closing the last document brings the welcome window back
        .onDisappear { ws.stopWatching(); Welcome.showIfNoDocuments() }
        .sheet(isPresented: $ws.showLog) { LogSheet(ws: ws) }
    }

    private var subtitle: String {
        let words = ws.wordCount
        return "\(words.formatted()) word\(words == 1 ? "" : "s")"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                if ws.outline.isEmpty { Text("No sections yet") }
                ForEach(ws.outline) { h in
                    Button(String(repeating: "    ", count: max(0, h.level - 1)) + h.title) { ws.editor?.goTo(line: h.line) }
                }
            } label: {
                Label("Outline", systemImage: "list.bullet.indent")
            }
            .help("Jump to a section")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Engine", selection: Binding(get: { ws.engine }, set: { ws.engineOverride = $0; ws.compile() })) {
                    ForEach(Engine.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Text(ws.engine.label).font(.callout)
            }
            .help("TeX engine. A “% !TEX program = xelatex” line in the file also sets it.")

            Button { ws.compile() } label: {
                if ws.isCompiling { ProgressView().controlSize(.small) } else { Label("Typeset", systemImage: "play.fill") }
            }
            .help("Typeset (⌘R)")

            Button { ws.showInPDF() } label: { Label("Show in PDF", systemImage: "doc.viewfinder") }
                .help("Show the cursor position in the PDF (⌘⇧J). ⌘-click the PDF to jump back.")
                .disabled(ws.pdfURL == nil)
        }
        ToolbarSpacer(.fixed)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { ws.openInlineBar() } label: { Label("Write with AI", systemImage: "sparkles") }
                .help("Write or edit with AI (⌘K)")
            Toggle(isOn: $showPreview) { Label("Preview", systemImage: "rectangle.righthalf.inset.filled") }
                .help("Show the PDF")
            Toggle(isOn: $showAI) { Label("AI Panel", systemImage: "sidebar.right") }
                .help("AI review and chat")
        }
    }
}

struct PreviewPane: View {
    let ws: Workspace

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if ws.pdfURL != nil {
                VStack(spacing: 0) {
                    if ws.pdfSearch.isVisible { PDFSearchBar(search: ws.pdfSearch) }
                    PDFPreview(workspace: ws, url: ws.pdfURL, version: ws.pdfVersion, target: ws.pdfTarget)
                }
            } else if ws.isCompiling {
                ProgressView("Typesetting…")
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "doc.richtext").font(.system(size: 40)).foregroundStyle(.tertiary)
                    Text(ws.errorCount > 0 ? "No PDF yet: fix the errors below" : "Press ⌘R to typeset")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if ws.isCompiling && ws.pdfURL != nil {
                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Typesetting").font(.caption) }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .glassEffect(.regular, in: .capsule)
                    .padding(10)
            }
        }
    }
}

/// Another program changed the same words the author was typing in.
struct DiskConflictBar: View {
    let ws: Workspace
    let conflict: Workspace.DiskConflict

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.merge").foregroundStyle(.orange)
            Text("Another program changed the same \(conflict.count == 1 ? "passage" : "\(conflict.count) passages") as you. You see its version.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if ws.text == conflict.theirs { Button("Use Mine") { ws.keepMine() } }
            Button("OK") { ws.diskConflict = nil }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }
}

struct IssuesBar: View {
    @Bindable var ws: Workspace
    @AppStorage("issuesExpanded") private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                status
                Spacer()
                if let r = ws.result, !r.issues.isEmpty {
                    Button("Copy") { Issue.copy(r.issues, fileName: ws.fileName) }
                        .buttonStyle(.borderless).font(.caption)
                        .help("Copy all errors and warnings")
                    Button(expanded ? "Hide" : "Show") { expanded.toggle() }.buttonStyle(.borderless).font(.caption)
                }
                Button("Log") { ws.showLog = true }.buttonStyle(.borderless).font(.caption).disabled(ws.result == nil)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            if expanded, let issues = ws.result?.issues, !issues.isEmpty {
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(issues) { IssueRow(ws: ws, issue: $0) }
                    }
                }
                .frame(height: min(CGFloat(issues.count) * 30 + 4, 180))
            }
        }
        .background(.bar)
    }

    @ViewBuilder private var status: some View {
        if ws.isCompiling {
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Typesetting…") }.font(.caption)
        } else if let r = ws.result {
            HStack(spacing: 10) {
                if ws.errorCount > 0 {
                    Label("\(ws.errorCount) error\(ws.errorCount == 1 ? "" : "s")", systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                } else {
                    Label("Typeset in \(r.duration.formatted(.number.precision(.fractionLength(1)))) s", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                if ws.warningCount > 0 {
                    Label("\(ws.warningCount) warning\(ws.warningCount == 1 ? "" : "s")", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .labelStyle(.titleAndIcon)
            .contentShape(Rectangle())
            .onTapGesture {
                expanded = true
                ws.revealFirstError()
            }
            .help(ws.errorCount > 0 ? "Go to the first error" : "Show warnings")
        } else {
            Text("Not typeset yet").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct IssueRow: View {
    let ws: Workspace
    let issue: Issue
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: issue.kind == .error ? "xmark.octagon.fill" : issue.kind == .warning ? "exclamationmark.triangle.fill" : "rectangle.compress.vertical")
                .foregroundStyle(issue.kind == .error ? .red : issue.kind == .warning ? .orange : .secondary)
                .frame(width: 16)
            if let line = issue.line {
                Text(issue.inCurrentFile ? "\(line)" : "\((issue.file as NSString?)?.lastPathComponent ?? ""):\(line)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 30, alignment: .trailing)
            }
            Text(issue.message).font(.caption).lineLimit(1).truncationMode(.tail)
            Spacer()
            if hover, ws.location(of: issue) != nil {
                Image(systemName: "arrow.right.circle").font(.caption).foregroundStyle(.secondary)
            }
            if issue.kind == .error && issue.line != nil && issue.inCurrentFile {
                Button { ws.fixWithAI(issue) } label: { Label("Fix with AI", systemImage: "sparkles") }
                    .buttonStyle(.borderless).font(.caption).opacity(hover ? 1 : 0.7)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(hover ? Color.primary.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { ws.reveal(issue) }
        .help(ws.location(of: issue) == nil ? issue.message
              : "Go to line \(issue.line ?? 0)\(issue.inCurrentFile ? "" : " in \((issue.file as NSString?)?.lastPathComponent ?? "")")")
        .contextMenu {
            Button("Copy") { Issue.copy([issue], fileName: ws.fileName) }
            Button("Copy All") { Issue.copy(ws.result?.issues ?? [issue], fileName: ws.fileName) }
            if ws.location(of: issue) != nil { Button("Go to Line") { ws.reveal(issue) } }
        }
    }
}

struct LogSheet: View {
    let ws: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("TeX log").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding()
            Divider()
            ScrollView([.vertical, .horizontal]) {
                Text(ws.result?.log ?? "")
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
        .frame(width: 760, height: 560)
    }
}

extension Issue {
    /// One issue per line, compiler style: "file:line: error: message".
    var copyText: String {
        let kindName = kind == .error ? "error" : kind == .warning ? "warning" : "bad box"
        let where_ = [file.map { ($0 as NSString).lastPathComponent }, line.map(String.init)].compactMap { $0 }.joined(separator: ":")
        return (where_.isEmpty ? "" : where_ + ": ") + kindName + ": " + message
    }

    static func copy(_ issues: [Issue], fileName: String) {
        let text = issues.map { i in
            var i = i
            if i.file == nil, i.inCurrentFile, i.line != nil { i.file = fileName }
            return i.copyText
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// HSplitView draws a 1 pt divider that is hard to grab. This finds the NSSplitView behind it and
/// gives it the thick, grabbable divider with a handle in the middle.
struct ThickSplitDivider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ v: NSView, context: Context) {}

    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                var v = self?.superview
                while let s = v, !(s is NSSplitView) { v = s.superview }
                guard let split = v as? NSSplitView, split.isVertical, split.dividerStyle != .paneSplitter else { return }
                split.dividerStyle = .paneSplitter
                split.adjustSubviews()
            }
        }
    }
}
