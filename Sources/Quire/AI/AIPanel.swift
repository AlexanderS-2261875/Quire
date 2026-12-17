import SwiftUI
import AppKit

struct AIPanel: View {
    @Bindable var ws: Workspace
    @AppStorage("aiTab") private var tab = "review"

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Label("Review", systemImage: "checklist").tag("review")
                Label("Chat", systemImage: "bubble.left.and.text.bubble.right").tag("chat")
                Label("Sources", systemImage: "books.vertical").tag("sources")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Divider()
            switch tab {
            case "chat": ChatView(ws: ws)
            case "sources": SourcesView(ws: ws)
            default: ReviewView(ws: ws)
            }
        }
        .frame(minWidth: 300)
    }
}

// MARK: - Review

struct ReviewView: View {
    @Bindable var ws: Workspace

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Focus", selection: $ws.reviewFocus) {
                    ForEach(AIService.reviewFoci) { Text($0.title).tag($0) }
                }
                TextField("Extra instructions (optional), e.g. “British spelling”", text: $ws.reviewExtra, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.roundedBorder)
                Toggle("Selection only", isOn: $ws.reviewSelectionOnly)
                    .disabled(!ws.hasSelection)
                    .toggleStyle(.checkbox)
                HStack {
                    ModelMenu(role: .review)
                    Spacer()
                    if ws.isReviewing {
                        ProgressView().controlSize(.small)
                        Button("Stop") { ws.cancelReview() }
                    } else {
                        Button {
                            ws.runReview()
                        } label: {
                            Label("Review", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(12)
            Divider()
            if ws.findings.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if ws.isReviewing {
                        ProgressView()
                        Text("Reading your document…").foregroundStyle(.secondary)
                    } else if let e = ws.reviewError {
                        ScrollView { Text(e).foregroundStyle(.secondary).textSelection(.enabled).padding() }
                    } else {
                        Image(systemName: "text.magnifyingglass").font(.system(size: 34)).foregroundStyle(.tertiary)
                        Text("AI review").font(.headline)
                        Text("Get comments on writing, maths and LaTeX, anchored to your text, with fixes you can apply in one click.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout)
                            .padding(.horizontal, 24)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        HStack {
                            Text("\(ws.findings.count) comments").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear") { ws.findings = []; ws.refreshMarks() }.buttonStyle(.borderless).font(.caption)
                        }
                        ForEach(ws.findings) { FindingCard(ws: ws, finding: $0) }
                    }
                    .padding(12)
                }
            }
        }
    }
}

struct FindingCard: View {
    let ws: Workspace
    let finding: AIService.Finding
    @State private var hover = false

    var body: some View {
        let located = ws.range(of: finding) != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color(nsColor: Workspace.color(for: finding.severity))).frame(width: 8, height: 8)
                Text(finding.category.isEmpty ? finding.severity.rawValue.capitalized : finding.category)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if !located { Text("text not found").font(.caption2).foregroundStyle(.tertiary) }
                Button { ws.dismissFinding(finding) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).font(.caption).opacity(hover ? 1 : 0.4)
            }
            Text(finding.issue).font(.callout).fixedSize(horizontal: false, vertical: true)
            if !finding.quote.isEmpty {
                if finding.suggestion.isEmpty {
                    Text(finding.quote).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(3)
                } else {
                    Text(DiffText.attributed(old: finding.quote, new: finding.suggestion))
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
            }
            if !finding.suggestion.isEmpty && located {
                HStack {
                    Spacer()
                    Button("Apply") { ws.applyFinding(finding) }.controlSize(.small).buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(hover ? 1 : 0.5)))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { ws.revealFinding(finding) }
    }
}

// MARK: - Chat

struct ChatView: View {
    @Bindable var ws: Workspace
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if ws.chat.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Ask about your document").font(.headline)
                                ForEach(["Explain what this theorem says", "Suggest a better title",
                                         "Draw this diagram in TikZ", "Write an abstract for this paper",
                                         "Why is my figure on the wrong page?"], id: \.self) { s in
                                    Button(s) { ws.sendChat(s) }.buttonStyle(.link)
                                }
                            }
                            .padding(.top, 8)
                        }
                        ForEach(ws.chat) { entry in ChatBubble(ws: ws, entry: entry).id(entry.id) }
                    }
                    .padding(12)
                }
                .onChange(of: ws.chat.last?.turn.text) {
                    if let id = ws.chat.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(send)
                HStack(spacing: 10) {
                    Toggle("Document", isOn: $ws.chatIncludesDocument).toggleStyle(.checkbox).font(.caption)
                        .help("Send the whole document as context")
                    Toggle("Sources", isOn: $ws.chatUsesSources).toggleStyle(.checkbox).font(.caption)
                        .help("Search your sources before answering")
                    Spacer()
                }
                HStack(spacing: 10) {
                    if ws.hasSelection { Label("Selection", systemImage: "text.cursor").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    ModelMenu(role: .write)
                    if !ws.chat.isEmpty {
                        Button { ws.clearChat() } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("Clear chat")
                    }
                    if ws.isChatting {
                        Button { ws.stopChat() } label: { Image(systemName: "stop.circle.fill") }.buttonStyle(.borderless)
                    } else {
                        Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title3) }
                            .buttonStyle(.borderless).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .padding(12)
        }
    }

    private func send() {
        guard !ws.isChatting else { return }
        ws.sendChat(draft)
        draft = ""
        focused = true
    }
}

struct ChatBubble: View {
    let ws: Workspace
    let entry: Workspace.ChatEntry

    var body: some View {
        if entry.turn.role == .user {
            HStack {
                Spacer(minLength: 30)
                Text(entry.turn.text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.15)))
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if entry.turn.text.isEmpty && entry.error == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        if let s = entry.status { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                ForEach(Array(Self.segments(entry.turn.text).enumerated()), id: \.offset) { _, seg in
                    if seg.isCode {
                        CodeBlock(ws: ws, code: seg.text)
                    } else {
                        Text(Self.markdown(seg.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !entry.turn.text.isEmpty {
                    EvidenceList(evidence: entry.evidence, used: Set(entry.evidence.map(\.id).filter { entry.turn.text.contains("[\($0)]") }))
                }
                if let e = entry.error {
                    Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
    }

    struct Segment { var text: String; var isCode: Bool }

    static func segments(_ s: String) -> [Segment] {
        var out: [Segment] = []
        var buf: [Substring] = []
        var inCode = false
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                let t = buf.joined(separator: "\n")
                if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || inCode { out.append(Segment(text: t, isCode: inCode)) }
                buf = []
                inCode.toggle()
            } else {
                buf.append(line)
            }
        }
        let t = buf.joined(separator: "\n")
        if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(Segment(text: t, isCode: inCode)) }
        return out
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s.trimmingCharacters(in: .newlines),
                               options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct CodeBlock: View {
    let ws: Workspace
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                Text(code).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).padding(10)
            }
            Divider()
            HStack(spacing: 12) {
                Button("Insert") { ws.insert(code, replacingSelection: false) }
                if ws.hasSelection { Button("Replace selection") { ws.insert(code, replacingSelection: true) } }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                } label: { Image(systemName: "doc.on.doc") }.help("Copy")
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    }
}
