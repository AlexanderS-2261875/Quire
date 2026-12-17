import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Models", systemImage: "cpu") { ModelsSettings() }
            Tab("AI", systemImage: "sparkles") { AISettings() }
            Tab("Writing", systemImage: "text.quote") { WritingSettings() }
            Tab("Editor", systemImage: "character.cursor.ibeam") { EditorSettings() }
        }
        .frame(width: 760, height: 600)
    }
}

struct EditorSettings: View {
    @AppStorage("fontSize") private var fontSize = 14.0
    @AppStorage("typesetOnSave") private var typesetOnSave = true
    @AppStorage("copyPDF") private var copyPDF = true
    @AppStorage("engine") private var engine = Engine.pdflatex.rawValue

    var body: some View {
        Form {
            Section("Editor") {
                Slider(value: $fontSize, in: 10...24, step: 1) { Text("Font size: \(Int(fontSize)) pt") }
            }
            Section("Typesetting") {
                Picker("Default engine", selection: $engine) {
                    ForEach(Engine.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Typeset when saving (⌘S)", isOn: $typesetOnSave)
                Toggle("Save the PDF next to the .tex file", isOn: $copyPDF)
                LabeledContent("TeX distribution") {
                    Text(TeX.find("latexmk").map { "latexmk at \(($0 as NSString).deletingLastPathComponent)" }
                         ?? "Not found: install MacTeX from tug.org/mactex")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct AISettings: View {
    @AppStorage("autocomplete") private var autocomplete = false
    private var store: ModelStore { .shared }

    var body: some View {
        Form {
            Section {
                ForEach(AIRole.allCases, id: \.self) { role in
                    Picker(role.label, selection: Binding(get: { store.profile(for: role)?.id ?? UUID() },
                                                          set: { store.setProfile($0, for: role) })) {
                        ForEach(store.profiles) { Text($0.name + ($0.isReady ? "" : " (needs setup)")).tag($0.id) }
                    }
                }
            } header: {
                Text("Which model does what")
            } footer: {
                Text("Use a strong model for writing and review and a fast, cheap one for autocomplete.")
            }
            Section {
                Toggle("Suggest the next words as you type (Tab accepts, ⌥Tab one word)", isOn: $autocomplete)
            } footer: {
                Text("After a short pause at the end of a word or sentence. Never inside math or comments. Apple Intelligence runs on this Mac for free; cloud models get the saved document once, cached, plus the text around the cursor.")
            }
        }
        .formStyle(.grouped)
    }
}

struct ModelsSettings: View {
    @State private var selection: UUID?
    private var store: ModelStore { .shared }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(store.profiles) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle().fill(p.isReady ? Color.green : Color.orange).frame(width: 7, height: 7)
                                Text(p.name)
                            }
                            Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .tag(p.id)
                    }
                    .onMove { store.profiles.move(fromOffsets: $0, toOffset: $1) }
                }
                Divider()
                HStack(spacing: 0) {
                    Menu {
                        ForEach(ModelProfile.presets, id: \.name) { preset in
                            Button(preset.name) {
                                var p = preset
                                p.id = UUID()
                                store.profiles.append(p)
                                selection = p.id
                            }
                        }
                    } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    Button {
                        if let s = selection, store.profiles.count > 1 {
                            Keychain.set("", for: s.uuidString)
                            store.profiles.removeAll { $0.id == s }
                            selection = store.profiles.first?.id
                        }
                    } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                    .buttonStyle(.borderless)
                    .disabled(selection == nil || store.profiles.count <= 1)
                    Spacer()
                }
                .padding(6)
            }
            .frame(width: 240)
            Divider()
            if let i = store.profiles.firstIndex(where: { $0.id == selection }) {
                ProfileEditor(profile: Binding(get: { store.profiles[min(i, store.profiles.count - 1)] },
                                               set: { if i < store.profiles.count { store.profiles[i] = $0 } }))
                    .id(store.profiles[i].id)
            } else {
                Text("Select a model, or add one with +").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selection == nil { selection = store.profiles.first?.id } }
    }
}

struct ProfileEditor: View {
    @Binding var profile: ModelProfile
    @State private var key = ""
    @State private var models: [String] = []
    @State private var status: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $profile.name)
                Picker("Provider", selection: $profile.kind) {
                    ForEach(ProviderKind.allCases) { Text($0.label).tag($0) }
                }
            }
            if profile.kind == .apple {
                Section {
                    LabeledContent("Status", value: AppleModel.status)
                } footer: {
                    Text("Apple's on-device model costs nothing and keeps your text on this Mac. It is fast and good for autocomplete, but sees only a few pages at a time, so Quire sends the passage around the cursor and the outline.")
                }
            } else if profile.kind == .command {
                Section {
                    TextField("Command", text: $profile.command, prompt: Text(#"claude -p --tools """#))
                        .font(.system(.body, design: .monospaced))
                } footer: {
                    Text("Any program that reads the prompt on standard input and prints the answer, e.g. `claude -p`, `llm -m gpt-4o`, `ollama run llama3`. Runs in your login shell.")
                }
            } else {
                Section {
                    TextField("Base URL", text: $profile.baseURL)
                    HStack {
                        TextField("Model", text: $profile.model, prompt: Text("model id"))
                        if !models.isEmpty {
                            Menu("Choose") { ForEach(models, id: \.self) { m in Button(m) { profile.model = m } } }
                                .fixedSize()
                        }
                        Button("Fetch list") { fetch() }.disabled(busy)
                    }
                    if profile.usesKey || profile.kind == .openAI {
                        SecureField("API key", text: $key)
                            .onSubmit { Keychain.set(key, for: profile.id.uuidString) }
                            .onChange(of: key) { Keychain.set(key, for: profile.id.uuidString) }
                    }
                    if profile.kind == .openAI {
                        Toggle("Fill-in-the-middle for autocomplete", isOn: Binding(
                            get: { profile.usesFillInMiddle }, set: { profile.fillInMiddle = $0 }))
                            .help("Sends the text before and after the cursor, like code completion. Use with a code model such as qwen2.5-coder.")
                    }
                } footer: {
                    Text(footer)
                }
            }
            Section {
                HStack {
                    Button("Test") { test() }.disabled(busy)
                    if busy { ProgressView().controlSize(.small) }
                    if let status { Text(status).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(4) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { key = profile.apiKey }
    }

    private var footer: String {
        switch profile.kind {
        case .anthropic: "Get a key at console.anthropic.com. Keys are stored in your Keychain."
        case .gemini: "Get a key at aistudio.google.com. Keys are stored in your Keychain."
        case .openAI: "Works with OpenAI, OpenRouter, Mistral, Groq, DeepSeek, Together, Ollama, LM Studio, vLLM and any other OpenAI-compatible server. Local servers need no key."
        case .command, .apple: ""
        }
    }

    private func fetch() {
        busy = true; status = nil
        let p = profile
        Task {
            do {
                models = try await LLM.listModels(p)
                status = models.isEmpty ? "No models listed." : "\(models.count) models found."
            } catch { status = error.localizedDescription }
            busy = false
        }
    }

    private func test() {
        busy = true; status = nil
        let p = profile
        Task {
            do {
                let req = LLMRequest(system: "Reply with a short greeting, nothing else.",
                                     turns: [ChatTurn(role: .user, text: "Say hello in LaTeX, e.g. \\textbf{Hello}.")], maxTokens: 200)
                let r = try await LLM.complete(p, req)
                status = "✓ " + r.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)
            } catch { status = "✕ " + error.localizedDescription }
            busy = false
        }
    }
}
