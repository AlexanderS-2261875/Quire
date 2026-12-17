import SwiftUI

/// ⌘K: tell the AI what to write or change, right where you're typing.
struct InlineAIBar: View {
    @Bindable var ws: Workspace
    @State private var instruction = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                TextField(ws.hasSelection ? "Edit the selection… e.g. “turn this into a table”"
                                          : "Write at the cursor… e.g. “a proof that √2 is irrational”",
                          text: $instruction, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(submit)
                ModelMenu(role: .write)
                Button { ws.showInlineBar = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(AIService.quickActions.filter { ws.hasSelection || !$0.needsSelection }) { a in
                        Button { ws.runInline(a.instruction, lookUp: a.looksUp, styled: a.styled) } label: {
                            Label(a.title, systemImage: a.symbol).font(.callout)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if !ws.hasSelection {
                        Text("Select text for more actions").font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .onAppear { focused = true }
        .onChange(of: ws.inlineFocusToken) { focused = true }
    }

    private func submit() {
        let t = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        ws.runInline(t)
        instruction = ""
    }
}

/// The AI's proposed edit, as a diff against the original, with Accept / Retry / Discard.
struct InlineEditCard: View {
    @Bindable var ws: Workspace
    let edit: Workspace.InlineEdit
    @State private var showDiff = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text(edit.instruction).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                Spacer()
                if edit.isStreaming {
                    if let s = edit.status { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    ProgressView().controlSize(.small)
                }
                if !edit.original.isEmpty && !edit.isStreaming {
                    Picker("", selection: $showDiff) {
                        Text("Changes").tag(true)
                        Text("Result").tag(false)
                    }
                    .pickerStyle(.segmented).fixedSize().labelsHidden()
                }
            }
            if let error = edit.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            ScrollView {
                Group {
                    if showDiff && !edit.original.isEmpty && !edit.isStreaming {
                        Text(DiffText.attributed(old: edit.original, new: edit.proposed))
                    } else {
                        Text(edit.proposed.isEmpty && edit.isStreaming ? (edit.status ?? "Writing…") : edit.proposed)
                            .foregroundStyle(edit.proposed.isEmpty ? .secondary : .primary)
                    }
                }
                .font(.system(size: 12.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            EditChecks(edit: edit)
            HStack {
                Button("Discard", role: .cancel) { ws.discardInline() }
                    .keyboardShortcut(.cancelAction)
                Button("Retry") { ws.retryInline() }.disabled(edit.isStreaming)
                Spacer()
                Text(edit.original.isEmpty ? "Inserts at the cursor" : "Replaces the highlighted text")
                    .font(.caption).foregroundStyle(.secondary)
                Button(edit.original.isEmpty ? "Insert" : "Accept") { ws.acceptInline() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(edit.isStreaming || edit.proposed.isEmpty)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 14, y: 4)
    }
}

/// Picks which model profile a role uses; also links to settings.
struct ModelMenu: View {
    let role: AIRole
    var compact = true
    private var store: ModelStore { .shared }

    var body: some View {
        Menu {
            ForEach(store.profiles) { p in
                Button {
                    store.setProfile(p.id, for: role)
                } label: {
                    if store.profile(for: role)?.id == p.id { Label(p.name, systemImage: "checkmark") }
                    else { Text(p.name + (p.isReady ? "" : "  (needs setup)")) }
                }
            }
            Divider()
            SettingsLink { Text("Manage models…") }
        } label: {
            Text(store.profile(for: role)?.name ?? "Choose model")
                .font(compact ? .caption : .callout)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
    }
}
