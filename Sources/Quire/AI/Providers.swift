import Foundation
import Security
import FoundationModels

// MARK: - Model profiles

enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case apple, anthropic, openAI, gemini, command
    var id: String { rawValue }
    var label: String {
        switch self {
        case .apple: "Apple Intelligence (on this Mac)"
        case .anthropic: "Anthropic (Claude API)"
        case .openAI: "OpenAI-compatible"
        case .gemini: "Google Gemini"
        case .command: "Command line"
        }
    }
}

/// One model the user can pick: a provider, its endpoint and a model name.
/// Works for any OpenAI-compatible server too (OpenAI, OpenRouter, Mistral, Groq, DeepSeek, Ollama, LM Studio…).
struct ModelProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var kind: ProviderKind
    var model: String = ""
    var baseURL: String = ""
    /// For `.command`: a shell command that reads the prompt on stdin and writes the answer to stdout.
    var command: String = ""
    /// For local OpenAI-compatible servers: send autocomplete as a fill-in-the-middle request
    /// (text before and after the cursor) instead of a chat prompt. `nil` means on for local servers.
    var fillInMiddle: Bool?

    var isLocal: Bool { baseURL.contains("localhost") || baseURL.contains("127.0.0.1") }
    var isOllama: Bool { kind == .openAI && baseURL.contains(":11434") }
    var usesFillInMiddle: Bool { kind == .openAI && (fillInMiddle ?? isLocal) }

    var usesKey: Bool {
        switch kind {
        case .command, .apple: false
        case .openAI: !isLocal
        default: true
        }
    }
    var apiKey: String { Keychain.get(id.uuidString) ?? "" }
    var isReady: Bool {
        switch kind {
        case .command: !command.isEmpty
        case .apple: AppleModel.isAvailable
        default: !model.isEmpty && (!usesKey || !apiKey.isEmpty)
        }
    }
    var subtitle: String {
        switch kind {
        case .command: command
        case .apple: "On-device · free · private"
        default: model.isEmpty ? kind.label : model
        }
    }

    static let presets: [ModelProfile] = [
        ModelProfile(name: "Apple Intelligence (on this Mac)", kind: .apple),
        ModelProfile(name: "Claude Code (your subscription)", kind: .command, command: #"claude -p --tools """#),
        ModelProfile(name: "Claude Opus 5.5", kind: .anthropic, model: "claude-opus-5-5", baseURL: "https://api.anthropic.com"),
        ModelProfile(name: "Claude Sonnet 5.5", kind: .anthropic, model: "claude-sonnet-5-5", baseURL: "https://api.anthropic.com"),
        ModelProfile(name: "Claude Haiku 5.5", kind: .anthropic, model: "claude-haiku-5-5", baseURL: "https://api.anthropic.com"),
        ModelProfile(name: "OpenAI", kind: .openAI, baseURL: "https://api.openai.com/v1"),
        ModelProfile(name: "Google Gemini", kind: .gemini, baseURL: "https://generativelanguage.googleapis.com"),
        ModelProfile(name: "OpenRouter", kind: .openAI, baseURL: "https://openrouter.ai/api/v1"),
        ModelProfile(name: "Mistral", kind: .openAI, baseURL: "https://api.mistral.ai/v1"),
        ModelProfile(name: "Ollama (local)", kind: .openAI, model: "qwen3:30b-a3b-instruct-2507-q4_K_M", baseURL: "http://localhost:11434/v1"),
        ModelProfile(name: "LM Studio (local)", kind: .openAI, baseURL: "http://localhost:1234/v1"),
        ModelProfile(name: "Custom OpenAI-compatible", kind: .openAI, baseURL: "https://"),
        ModelProfile(name: "Custom command", kind: .command, command: "llm"),
    ]
}

enum AIRole: String, CaseIterable, Codable {
    case write, review, complete
    var label: String {
        switch self {
        case .write: "Writing & chat"
        case .review: "Review"
        case .complete: "Autocomplete"
        }
    }
}

@Observable
final class ModelStore {
    static let shared = ModelStore()

    var profiles: [ModelProfile] { didSet { save() } }
    var roles: [AIRole: UUID] { didSet { save() } }

    private init() {
        let d = UserDefaults.standard
        if let data = d.data(forKey: "profiles"), let p = try? JSONDecoder().decode([ModelProfile].self, from: data), !p.isEmpty {
            profiles = p
        } else {
            let names = ["Apple Intelligence (on this Mac)", "Claude Code (your subscription)", "Claude Opus 5.5", "Claude Haiku 5.5", "Ollama (local)"]
            profiles = names.compactMap { n in ModelProfile.presets.first { $0.name == n } }.map { var p = $0; p.id = UUID(); return p }
        }
        if let data = d.data(forKey: "roles"), let r = try? JSONDecoder().decode([AIRole: UUID].self, from: data) {
            roles = r
        } else {
            roles = [:]
        }
        // existing setups get the on-device model once, as the free default for autocomplete
        if !d.bool(forKey: "addedAppleModel") {
            d.set(true, forKey: "addedAppleModel")
            if !profiles.contains(where: { $0.kind == .apple }), var apple = ModelProfile.presets.first(where: { $0.kind == .apple }) {
                apple.id = UUID()
                profiles.insert(apple, at: 0)
            }
            if AppleModel.isAvailable { roles[.complete] = profiles.first { $0.kind == .apple }?.id }
        }
        let general = profiles.first { $0.kind != .apple } ?? profiles.first
        if roles[.write] == nil { roles[.write] = general?.id }
        if roles[.review] == nil { roles[.review] = general?.id }
        if roles[.complete] == nil {
            roles[.complete] = (AppleModel.isAvailable ? profiles.first { $0.kind == .apple } : nil)?.id
                ?? (profiles.first { $0.model.contains("haiku") } ?? general)?.id
        }
    }

    private func save() {
        let d = UserDefaults.standard
        d.set(try? JSONEncoder().encode(profiles), forKey: "profiles")
        d.set(try? JSONEncoder().encode(roles), forKey: "roles")
    }

    func profile(for role: AIRole) -> ModelProfile? {
        profiles.first { $0.id == roles[role] } ?? profiles.first
    }
    func setProfile(_ id: UUID, for role: AIRole) { roles[role] = id }
}

// MARK: - Keychain

enum Keychain {
    private static let service = "app.quire.editor.apikeys"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String, for account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - Requests

struct ChatTurn: Codable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var role: Role
    var text: String
}

struct LLMRequest {
    var system: String
    var turns: [ChatTurn]
    var maxTokens = 16000
    /// Short, latency-sensitive requests (autocomplete).
    var quick = false
    /// A large, rarely changing block (the whole document) sent before the turns.
    /// Anthropic caches it explicitly; OpenAI and Gemini cache such a stable prefix on their own.
    var document: String?
    /// Text before and after the cursor, for providers that do fill-in-the-middle.
    var fill: (prefix: String, suffix: String)?
}

struct LLMError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

enum LLM {
    static func stream(_ profile: ModelProfile, _ req: LLMRequest) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let fim = req.fill != nil && profile.usesFillInMiddle ? await supportsInsert(profile) : false
                    switch profile.kind {
                    case .apple: try await AppleModel.respond(req, continuation)
                    case .openAI where fim:
                        try await fillInMiddle(profile, req, continuation)
                    case .openAI where req.quick && profile.isOllama:
                        try await ollamaChat(profile, req, continuation)
                    case .anthropic: try await anthropic(profile, req, continuation)
                    case .openAI: try await openAI(profile, req, continuation)
                    case .gemini: try await gemini(profile, req, continuation)
                    case .command: try await command(profile, req, continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Collects a whole answer.
    static func complete(_ profile: ModelProfile, _ req: LLMRequest) async throws -> String {
        var out = ""
        for try await chunk in stream(profile, req) { out += chunk }
        return out
    }

    private static func trimmed(_ s: String) -> String {
        var s = s.trimmingCharacters(in: .whitespaces)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private static func post(_ url: String, headers: [String: String], body: [String: Any]) throws -> URLRequest {
        guard let u = URL(string: url) else { throw LLMError(message: "Invalid URL: \(url)") }
        var r = URLRequest(url: u)
        r.httpMethod = "POST"
        r.timeoutInterval = 600
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        return r
    }

    /// Calls `handle` with each `data:` payload of a server-sent-events response; raises HTTP errors with the server's message.
    private static func events(_ request: URLRequest, _ handle: ([String: Any]) throws -> Void) async throws {
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var body = ""
            for try await line in bytes.lines { body += line; if body.count > 4000 { break } }
            throw LLMError(message: "HTTP \(http.statusCode): \(errorMessage(body))")
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            if let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] {
                try handle(obj)
            }
        }
    }

    private static func errorMessage(_ body: String) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: Data(body.utf8)) {
            if let d = obj as? [String: Any] {
                if let e = d["error"] as? [String: Any], let m = e["message"] as? String { return m }
                if let m = d["error"] as? String { return m }
                if let m = d["message"] as? String { return m }
            }
            if let a = obj as? [[String: Any]], let e = a.first?["error"] as? [String: Any], let m = e["message"] as? String { return m }
        }
        return String(body.prefix(400))
    }

    // Anthropic Messages API
    private static func anthropic(_ p: ModelProfile, _ req: LLMRequest,
                                  _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        let base = trimmed(p.baseURL.isEmpty ? "https://api.anthropic.com" : p.baseURL)
        var body: [String: Any] = [
            "model": p.model, "max_tokens": req.quick ? 1024 : req.maxTokens, "stream": true,
            "system": anthropicSystem(req),
            "messages": req.turns.map { ["role": $0.role.rawValue, "content": $0.text] },
        ]
        if req.quick { body["output_config"] = ["effort": "low"] }
        var headers = ["x-api-key": p.apiKey, "anthropic-version": "2026-10-21"]
        // Newer models can decline a request; let the API retry it on a suitable model instead.
        let supportsFallback = ["claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5", "claude-fable-5-1", "claude-fable-5-2"]
            .contains(p.model)
        if supportsFallback && base.contains("api.anthropic.com") {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        try await events(try post("\(base)/v1/messages", headers: headers, body: body)) { e in
            switch e["type"] as? String {
            case "content_block_delta":
                if let d = e["delta"] as? [String: Any], d["type"] as? String == "text_delta", let t = d["text"] as? String {
                    out.yield(t)
                }
            case "message_delta":
                if let d = e["delta"] as? [String: Any], d["stop_reason"] as? String == "refusal" {
                    throw LLMError(message: "The model declined this request.")
                }
            case "error":
                let m = (e["error"] as? [String: Any])?["message"] as? String ?? "Unknown error"
                throw LLMError(message: m)
            default: break
            }
        }
    }

    /// The system prompt, with the document as a separately cached block: later requests only pay for what changed.
    private static func anthropicSystem(_ req: LLMRequest) -> Any {
        guard let doc = req.document else { return req.system }
        return [
            ["type": "text", "text": req.system],
            ["type": "text", "text": doc, "cache_control": ["type": "ephemeral"]],
        ]
    }

    /// Other providers get the document at the start of the system prompt, so the prefix stays the same between requests.
    private static func plainSystem(_ req: LLMRequest) -> String {
        guard let doc = req.document else { return req.system }
        return doc + "\n\n" + req.system
    }

    private static func ollamaRoot(_ p: ModelProfile) -> String {
        let base = trimmed(p.baseURL)
        return base.hasSuffix("/v1") ? String(base.dropLast(3)) : base
    }

    /// Which Ollama models can fill in the middle. Chat models like Qwen3 or Gemma can't, and Ollama
    /// refuses the request, so those get a chat prompt instead. Other servers: trust the profile's switch.
    private static var insertSupport: [String: Bool] = [:]
    private static func supportsInsert(_ p: ModelProfile) async -> Bool {
        guard p.isOllama else { return true }
        let key = ollamaRoot(p) + "|" + p.model
        if let known = insertSupport[key] { return known }
        guard let r = try? post("\(ollamaRoot(p))/api/show", headers: [:], body: ["model": p.model]),
              let (data, _) = try? await URLSession.shared.data(for: r),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let caps = obj["capabilities"] as? [String] else { return false }
        let ok = caps.contains("insert")
        insertSupport[key] = ok
        return ok
    }

    /// Ollama's own chat API, for autocomplete: thinking off (Qwen3 and others would think first),
    /// and the model kept in memory for a while so the next suggestion doesn't wait for a reload.
    private static func ollamaChat(_ p: ModelProfile, _ req: LLMRequest,
                                   _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        var messages: [[String: Any]] = [["role": "system", "content": plainSystem(req)]]
        messages += req.turns.map { ["role": $0.role.rawValue, "content": $0.text] }
        let body: [String: Any] = [
            "model": p.model, "messages": messages, "stream": true, "think": false, "keep_alive": "30m",
            "options": ["temperature": 0.3, "num_predict": req.maxTokens],
        ]
        var headers: [String: String] = [:]
        if !p.apiKey.isEmpty { headers["authorization"] = "Bearer \(p.apiKey)" }
        let (bytes, response) = try await URLSession.shared.bytes(for: try post("\(ollamaRoot(p))/api/chat", headers: headers, body: body))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            var b = ""
            for try await line in bytes.lines { b += line; if b.count > 4000 { break } }
            throw LLMError(message: "HTTP \(http.statusCode): \(errorMessage(b))")
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let e = obj["error"] as? String { throw LLMError(message: e) }
            if let t = (obj["message"] as? [String: Any])?["content"] as? String { out.yield(t) }
            if obj["done"] as? Bool == true { break }
        }
    }

    /// Loads an Ollama model into memory ahead of time, so the first suggestion doesn't wait for it.
    static func warmUp(_ p: ModelProfile) {
        guard p.isOllama, !p.model.isEmpty,
              let r = try? post("\(ollamaRoot(p))/api/generate", headers: [:], body: ["model": p.model, "keep_alive": "30m"]) else { return }
        URLSession.shared.dataTask(with: r).resume()
    }

    // Fill-in-the-middle for local models (Ollama, LM Studio, llama.cpp, vLLM)
    private static func fillInMiddle(_ p: ModelProfile, _ req: LLMRequest,
                                     _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        guard let fill = req.fill else { return }
        let base = trimmed(p.baseURL)
        var headers: [String: String] = [:]
        if !p.apiKey.isEmpty { headers["authorization"] = "Bearer \(p.apiKey)" }
        let stops = ["\n\n", "\\section", "\\subsection", "\\end{document}"]
        if base.contains(":11434") {
            // Ollama's own API applies the model's fill-in-the-middle template
            let root = ollamaRoot(p)
            let body: [String: Any] = [
                "model": p.model, "prompt": fill.prefix, "suffix": fill.suffix, "stream": true, "keep_alive": "30m",
                "options": ["temperature": 0.2, "num_predict": req.maxTokens, "stop": stops],
            ]
            let (bytes, response) = try await URLSession.shared.bytes(for: try post("\(root)/api/generate", headers: headers, body: body))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                var b = ""
                for try await line in bytes.lines { b += line; if b.count > 4000 { break } }
                throw LLMError(message: "HTTP \(http.statusCode): \(errorMessage(b))")
            }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                if let e = obj["error"] as? String { throw LLMError(message: e) }
                if let t = obj["response"] as? String { out.yield(t) }
                if obj["done"] as? Bool == true { break }
            }
            return
        }
        // OpenAI-style completions with a suffix (LM Studio, llama.cpp server, vLLM)
        let body: [String: Any] = [
            "model": p.model, "prompt": fill.prefix, "suffix": fill.suffix, "stream": true,
            "max_tokens": req.maxTokens, "temperature": 0.2, "stop": stops,
        ]
        try await events(try post("\(base)/completions", headers: headers, body: body)) { e in
            if let err = e["error"] as? [String: Any] { throw LLMError(message: err["message"] as? String ?? "Error") }
            if let c = (e["choices"] as? [[String: Any]])?.first, let t = c["text"] as? String { out.yield(t) }
        }
    }

    // OpenAI chat completions (and every server that speaks it)
    private static func openAI(_ p: ModelProfile, _ req: LLMRequest,
                               _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        let base = trimmed(p.baseURL)
        var messages: [[String: Any]] = [["role": "system", "content": plainSystem(req)]]
        messages += req.turns.map { ["role": $0.role.rawValue, "content": $0.text] }
        let body: [String: Any] = ["model": p.model, "stream": true, "messages": messages]
        var headers: [String: String] = [:]
        if !p.apiKey.isEmpty { headers["authorization"] = "Bearer \(p.apiKey)" }
        if base.contains("openrouter.ai") { headers["X-Title"] = "Quire" }
        try await events(try post("\(base)/chat/completions", headers: headers, body: body)) { e in
            if let err = e["error"] as? [String: Any] { throw LLMError(message: err["message"] as? String ?? "Error") }
            if let c = (e["choices"] as? [[String: Any]])?.first, let d = c["delta"] as? [String: Any],
               let t = d["content"] as? String {
                out.yield(t)
            }
        }
    }

    // Google Gemini
    private static func gemini(_ p: ModelProfile, _ req: LLMRequest,
                               _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        let base = trimmed(p.baseURL.isEmpty ? "https://generativelanguage.googleapis.com" : p.baseURL)
        let model = p.model.hasPrefix("models/") ? String(p.model.dropFirst(7)) : p.model
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": plainSystem(req)]]],
            "contents": req.turns.map { ["role": $0.role == .user ? "user" : "model", "parts": [["text": $0.text]]] },
        ]
        let url = "\(base)/v1beta/models/\(model):streamGenerateContent?alt=sse"
        try await events(try post(url, headers: ["x-goog-api-key": p.apiKey], body: body)) { e in
            if let err = e["error"] as? [String: Any] { throw LLMError(message: err["message"] as? String ?? "Error") }
            let parts = ((e["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
            for part in parts ?? [] where part["thought"] as? Bool != true {
                if let t = part["text"] as? String { out.yield(t) }
            }
        }
    }

    // Any command-line tool: prompt on stdin, answer on stdout
    private static func command(_ p: ModelProfile, _ req: LLMRequest,
                                _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        var prompt = plainSystem(req) + "\n\n"
        if req.turns.count == 1 {
            prompt += req.turns[0].text
        } else {
            for t in req.turns { prompt += (t.role == .user ? "## User\n" : "## Assistant\n") + t.text + "\n\n" }
            prompt += "## Assistant\n"
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-lc", p.command]
        proc.currentDirectoryURL = FileManager.default.temporaryDirectory
        // a CLI like `claude` refuses to start if it thinks it is nested in its own session
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k == "CLAUDECODE" || k.hasPrefix("CLAUDE_CODE_") { env.removeValue(forKey: k) }
        proc.environment = env
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        proc.standardInput = stdin
        proc.standardOutput = stdout
        proc.standardError = stderr

        let reader = stdout.fileHandleForReading
        let chunks = AsyncStream<Data> { c in
            reader.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil; c.finish() } else { c.yield(d) }
            }
        }
        try proc.run()
        let input = Data(prompt.utf8)
        DispatchQueue.global().async {
            stdin.fileHandleForWriting.write(input)
            try? stdin.fileHandleForWriting.close()
        }
        try await withTaskCancellationHandler {
            var pending = Data()
            var all = ""
            for await d in chunks {
                all += String(decoding: d, as: UTF8.self)
                pending.append(d)
                // only emit complete UTF-8 sequences
                if let s = String(data: pending, encoding: .utf8) { out.yield(s); pending.removeAll() }
            }
            if !pending.isEmpty { out.yield(String(decoding: pending, as: UTF8.self)) }
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                var err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { err = String(all.suffix(400)) }
                throw LLMError(message: "`\(p.command)` exited with \(proc.terminationStatus). \(err.prefix(400))")
            }
        } onCancel: {
            proc.terminate()
        }
    }

    // MARK: Model lists

    static func listModels(_ p: ModelProfile) async throws -> [String] {
        let base = trimmed(p.baseURL)
        var r: URLRequest
        switch p.kind {
        case .anthropic:
            r = URLRequest(url: URL(string: "\(base.isEmpty ? "https://api.anthropic.com" : base)/v1/models?limit=100")!)
            r.setValue(p.apiKey, forHTTPHeaderField: "x-api-key")
            r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        case .openAI:
            guard let u = URL(string: "\(base)/models") else { throw LLMError(message: "Invalid URL") }
            r = URLRequest(url: u)
            if !p.apiKey.isEmpty { r.setValue("Bearer \(p.apiKey)", forHTTPHeaderField: "authorization") }
        case .gemini:
            r = URLRequest(url: URL(string: "\(base.isEmpty ? "https://generativelanguage.googleapis.com" : base)/v1beta/models?pageSize=200")!)
            r.setValue(p.apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .command, .apple:
            return []
        }
        r.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: r)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LLMError(message: "HTTP \(http.statusCode): \(errorMessage(String(decoding: data, as: UTF8.self)))")
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if p.kind == .gemini {
            return (obj["models"] as? [[String: Any]] ?? [])
                .filter { ($0["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") }
                .compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
        }
        return (obj["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.sorted()
    }
}

// MARK: - Apple Intelligence

/// The language model built into macOS: free, on this Mac, nothing leaves it. Its context is small
/// (a few thousand words), so callers send a well-chosen excerpt instead of the whole document.
enum AppleModel {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    static var status: String {
        switch SystemLanguageModel.default.availability {
        case .available: return "Ready. Runs on this Mac, free and private."
        case .unavailable(.deviceNotEligible): return "This Mac doesn't support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings."
        case .unavailable(.modelNotReady): return "The model is still downloading. Try again in a while."
        case .unavailable: return "Apple Intelligence is not available right now."
        }
    }

    static func respond(_ req: LLMRequest, _ out: AsyncThrowingStream<String, Error>.Continuation) async throws {
        guard isAvailable else { throw LLMError(message: status) }
        var prompt = ""
        if let doc = req.document { prompt += doc + "\n\n" }
        if req.turns.count == 1 {
            prompt += req.turns[0].text
        } else {
            for t in req.turns { prompt += (t.role == .user ? "## User\n" : "## Assistant\n") + t.text + "\n\n" }
            prompt += "## Assistant\n"
        }
        let session = LanguageModelSession(instructions: req.system)
        let options = GenerationOptions(temperature: req.quick ? 0.3 : 0.7,
                                        maximumResponseTokens: min(req.maxTokens, 1000)) // the answer shares the small context
        var sent = ""
        do {
            for try await snapshot in session.streamResponse(to: prompt, options: options) {
                try Task.checkCancellation()
                let full = snapshot.content
                if full.hasPrefix(sent) { out.yield(String(full.dropFirst(sent.count))) }
                sent = full
            }
        } catch let e as LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize: throw LLMError(message: "Too much text for the on-device model. Select less, or use another model.")
            case .guardrailViolation: throw LLMError(message: "The on-device model declined this request.")
            default: throw LLMError(message: e.localizedDescription)
            }
        }
    }
}
