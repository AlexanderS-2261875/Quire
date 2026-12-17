import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The AI panel's Sources tab: what the AI may look things up in.
struct SourcesView: View {
    @Bindable var ws: Workspace
    @AppStorage("lookUp") private var lookUp = true
    @AppStorage("findPapers") private var findPapers = false
    @State private var query = ""
    @State private var dropping = false

    var body: some View {
        @Bindable var library = ws.library
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Look facts up before writing", isOn: $lookUp)
                Toggle("Use files next to this document", isOn: $library.includeFolder).disabled(ws.fileURL == nil)
                Toggle("Find papers online (Crossref)", isOn: $findPapers)
                    .help("Sends the search words, not your text, to api.crossref.org")
                HStack {
                    TextField("Try a search in your sources", text: $query).textFieldStyle(.roundedBorder)
                    Button("Add…", systemImage: "plus") { pick() }
                }
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            Divider()
            if library.items.isEmpty && library.added.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    if library.isIndexing { ProgressView() } else {
                        Image(systemName: "books.vertical").font(.system(size: 34)).foregroundStyle(.tertiary)
                        Text("No sources yet").font(.headline)
                        Text("Drop slides, papers, notes or a whole folder here. The AI searches them before it writes and shows which ones it used.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary).font(.callout).padding(.horizontal, 24)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                List {
                    if !library.added.isEmpty {
                        Section("Added") {
                            ForEach(library.added, id: \.self) { u in
                                row(u, detail: addedDetail(u)) { library.remove(u) }
                            }
                        }
                    }
                    let near = library.items.filter(\.isNeighbour)
                    if !near.isEmpty {
                        Section("Next to the document") { ForEach(near) { row($0.url, detail: passages($0.passages), remove: nil) } }
                    }
                }
                .listStyle(.inset)
            } else {
                let hits = library.search(query, limit: 12)
                List {
                    if hits.isEmpty { Text("Nothing found").foregroundStyle(.secondary) }
                    ForEach(hits, id: \.self) { p in
                        VStack(alignment: .leading, spacing: 4) {
                            Button(p.place) { NSWorkspace.shared.open(p.file) }.buttonStyle(.link).font(.caption.weight(.semibold))
                            Text(p.text).font(.callout).lineLimit(6).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.inset)
            }
            if library.isIndexing && !library.items.isEmpty {
                HStack { ProgressView().controlSize(.small); Text("Reading…").font(.caption).foregroundStyle(.secondary) }.padding(6)
            }
        }
        .background(dropping ? Color.accentColor.opacity(0.1) : .clear)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            library.add(files)
            return !files.isEmpty
        } isTargeted: { dropping = $0 }
        .onAppear { library.refresh() }
    }

    private func passages(_ n: Int) -> String { n == 0 ? "no text found (a scan?)" : "\(n) passages" }

    private func addedDetail(_ u: URL) -> String {
        if !FileManager.default.fileExists(atPath: u.path) { return "missing" }
        let own = ws.library.items.filter { $0.url == u || $0.url.path.hasPrefix(u.path + "/") }
        if own.isEmpty { return ws.library.isIndexing ? "reading…" : "nothing readable" }
        let n = own.reduce(0) { $0 + $1.passages }
        return own.count == 1 && own[0].url == u ? passages(n) : "\(own.count) files, \(n) passages"
    }

    private func row(_ u: URL, detail: String, remove: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: u.path)).resizable().frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(u.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let remove {
                Button("Remove", systemImage: "xmark", action: remove).labelStyle(.iconOnly).buttonStyle(.borderless)
                    .help("Stop using this source. The file itself stays.")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { NSWorkspace.shared.open(u) }
        .help(u.path)
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = SourceReader.extensions.compactMap { UTType(filenameExtension: $0) } + [.folder]
        p.prompt = "Add"
        if p.runModal() == .OK { ws.library.add(p.urls) }
    }
}

/// The sources behind an answer, each one opening its file or web page.
struct EvidenceList: View {
    let evidence: [Evidence]
    /// nil: the model didn't say which it used.
    let used: Set<Int>?
    @State private var open = false

    private var shown: [Evidence] { used.map { u in evidence.filter { u.contains($0.id) } } ?? evidence }

    var body: some View {
        if evidence.isEmpty { EmptyView() } else if shown.isEmpty {
            Label("No source used. \(evidence.count) passages were found but didn’t fit.", systemImage: "books.vertical")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            DisclosureGroup(isExpanded: $open) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(shown) { e in
                            VStack(alignment: .leading, spacing: 2) {
                                if let target = e.file ?? e.link {
                                    Button("[\(e.id)] \(e.title)") { NSWorkspace.shared.open(target) }.buttonStyle(.link)
                                } else { Text("[\(e.id)] \(e.title)") }
                                Text(e.text).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
                .fixedSize(horizontal: false, vertical: true)
            } label: {
                Label((used == nil ? "Looked at " : "Based on ") + names, systemImage: "books.vertical").lineLimit(1).truncationMode(.tail)
            }
            .font(.caption)
        }
    }

    private var names: String {
        var seen = Set<String>()
        return shown.map(\.title).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}

/// What to look at before accepting an edit.
struct EditChecks: View {
    let edit: Workspace.InlineEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            EvidenceList(evidence: edit.evidence, used: edit.used)
            ForEach(edit.problems, id: \.self) {
                Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !edit.remainingTells.isEmpty {
                Label("Still sounds like AI: " + edit.remainingTells.map { "“\($0)”" }.joined(separator: ", "), systemImage: "quote.bubble")
                    .foregroundStyle(.orange)
            }
            if edit.removedTells > 0 {
                Label("\(edit.removedTells) stock phrase\(edit.removedTells == 1 ? "" : "s") rewritten", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .textSelection(.enabled)
    }
}

// MARK: - Settings › Writing

struct WritingSettings: View {
    @State private var style = WritingStyle.shared
    @AppStorage("lookUp") private var lookUp = true
    @AppStorage("findPapers") private var findPapers = false

    var body: some View {
        Form {
            Section {
                ForEach(style.samples) { s in
                    HStack {
                        Text(s.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("\(s.words) words").foregroundStyle(.secondary)
                        Button("Remove", systemImage: "xmark") { style.samples.removeAll { $0.id == s.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button("Add Texts…") { pick() }
                    Button(style.guide.isEmpty ? "Learn My Style" : "Learn Again") { learn() }
                        .disabled(style.samples.isEmpty || style.isLearning)
                    if style.isLearning { ProgressView().controlSize(.small) }
                    if let e = style.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(3) }
                }
            } header: { Text("Texts you wrote yourself") } footer: {
                Text("Add a few pages you wrote without AI, in each language you write in. The AI imitates the passages closest to what it is writing. With a cloud model, those passages are sent along.")
            }
            Section {
                TextEditor(text: $style.guide).font(.callout).frame(minHeight: 90)
            } header: { Text("Your style, as learned") } footer: { Text("Learn My Style fills this in with your writing model. Edit it freely.") }
            Section {
                TextField("Rules", text: $style.rules, prompt: Text("e.g. Belgian Dutch, “we” in proofs, no exclamation marks"), axis: .vertical)
                    .lineLimit(2...6).labelsHidden()
            } header: { Text("Your own rules") }
            Section {
                Toggle("Avoid and rewrite phrases that sound like AI", isOn: $style.avoidTells)
                Toggle("Look facts up in your sources before writing", isOn: $lookUp)
                Toggle("Find papers online (Crossref)", isOn: $findPapers)
            } footer: { Text("Phrases that appear in your own texts are never treated as AI. Crossref gets only search words, never your text. Choose sources per document in the AI panel, under Sources.") }
        }
        .formStyle(.grouped)
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = SourceReader.extensions.subtracting(["bib"]).compactMap { UTType(filenameExtension: $0) }
        p.prompt = "Add"
        guard p.runModal() == .OK else { return }
        let urls = p.urls
        Task { await style.add(files: urls) }
    }

    private func learn() {
        guard let profile = ModelStore.shared.profile(for: .write) else { return }
        guard profile.isReady else { style.error = "“\(profile.name)” isn’t set up yet."; return }
        Task { await style.learn(with: profile) }
    }
}
