import Foundation

/// Where Quire keeps its own files (writing samples, source lists). QUIRE_DATA_DIR moves it for tests.
nonisolated enum AppData {
    static var dir: URL {
        let d = ProcessInfo.processInfo.environment["QUIRE_DATA_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL.applicationSupportDirectory.appendingPathComponent("Quire")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        (try? Data(contentsOf: dir.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    static func save(_ value: some Encodable, _ name: String) {
        try? JSONEncoder().encode(value).write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}

/// How the author writes: texts of their own, a style guide learned from them, and rules they typed.
/// All writing requests carry it, so any model adapts without training.
@Observable
final class WritingStyle {
    static let shared = WritingStyle()

    struct Sample: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var paragraphs: [String]
        var words: Int { paragraphs.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count } }
    }
    private struct Stored: Codable { var samples: [Sample]; var guide: String; var rules: String; var avoidTells: Bool }

    var samples: [Sample] { didSet { index = nil; knownText = nil; save() } }
    /// Learned from the samples by a model; the author can edit it.
    var guide: String { didSet { save() } }
    /// The author's own instructions.
    var rules: String { didSet { save() } }
    var avoidTells: Bool { didSet { save() } }
    var isLearning = false
    var error: String?

    @ObservationIgnored private var index: SearchIndex?
    @ObservationIgnored private var knownText: String?

    private init() {
        let s = AppData.load(Stored.self, "style.json")
        samples = s?.samples ?? []
        guide = s?.guide ?? ""
        rules = s?.rules ?? ""
        avoidTells = s?.avoidTells ?? true
    }
    private func save() {
        AppData.save(Stored(samples: samples, guide: guide, rules: rules, avoidTells: avoidTells), "style.json")
    }

    /// The author's prose, so their own habits aren't flagged as AI writing.
    var known: String {
        if let k = knownText { return k }
        let k = samples.flatMap(\.paragraphs).joined(separator: "\n")
        knownText = k
        return k
    }

    // MARK: Samples

    func add(text: String, isLaTeX: Bool, name: String) {
        let p = Self.prose(text, isLaTeX: isLaTeX)
        guard !p.isEmpty else { error = "No running text found in \(name)."; return }
        error = nil
        samples.removeAll { $0.name == name }
        samples.append(Sample(name: name, paragraphs: p))
    }

    func add(files: [URL]) async {
        for url in files {
            let passages = await Task.detached { SourceReader.read(url) }.value
            add(text: passages.map(\.text).joined(separator: "\n\n"), isLaTeX: url.pathExtension.lowercased() == "tex",
                name: url.lastPathComponent)
        }
    }

    /// Whole paragraphs of running text: no headings, lists of commands, tables or displayed maths.
    static func prose(_ text: String, isLaTeX: Bool) -> [String] {
        var t = text
        if isLaTeX {
            if let r = t.range(of: "\\begin{document}") { t = String(t[r.upperBound...]) }
            t = t.replacingOccurrences(of: #"(?m)(?<!\\)%.*$"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?m)^\s*\\(?:(?:sub)*section|chapter|part|label|begin|end|maketitle|caption|includegraphics|centering)\b.*$"#,
                                       with: "\n", options: .regularExpression)
        }
        return t.components(separatedBy: "\n\n")
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { p in
                let words = p.split(separator: " ")
                let letters = p.filter { $0.isLetter || $0 == " " }.count
                return words.count >= 18 && Double(letters) / Double(max(p.count, 1)) > 0.8 && p.contains(".")
            }
            .map { String($0.prefix(1200)) }
            .prefix(200).map { $0 }
    }

    /// Reads the samples with a model and writes down how the author writes.
    func learn(with profile: ModelProfile) async {
        guard !samples.isEmpty else { return }
        isLearning = true
        error = nil
        defer { isLearning = false }
        // spread over all samples
        var picked: [String] = []
        var size = 0
        let limit = profile.kind == .apple ? 5000 : 24000
        let lists = samples.map(\.paragraphs)
        outer: for i in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where i < l.count {
                if size + l[i].count > limit { break outer }
                picked.append(l[i]); size += l[i].count
            }
        }
        let system = """
        You analyse how an author writes so that another writer can imitate them. Describe only what you see in the text. \
        Reply with 6 to 10 short rules, one per line starting with "- ", written as instructions. Cover: language and spelling, \
        sentence length and rhythm, person (I, we, impersonal), formality, how paragraphs open and close, how terms are introduced, \
        how examples and maths are worked into sentences, linking words, and punctuation habits. \
        Don't quote whole sentences, don't mention the subject matter, and say nothing about citations, headings or layout. \
        The measurements are exact: never write a rule that goes against them. No introduction, no conclusion.

        Measured over all texts: \(measurements)
        """
        do {
            let raw = try await LLM.complete(profile, LLMRequest(system: system, turns: [
                ChatTurn(role: .user, text: picked.joined(separator: "\n\n")),
            ]))
            let g = AIService.stripFences(raw)
            if g.isEmpty { error = "The model returned nothing." } else { guide = String(g.prefix(3000)) }
        } catch { self.error = error.localizedDescription }
    }

    /// Counted, not guessed: models are bad at noticing what a text does not contain.
    private var measurements: String {
        let t = known
        let sentences = t.split { ".!?".contains($0) }.map { $0.split(whereSeparator: \.isWhitespace).count }.filter { $0 > 1 }.sorted()
        guard !sentences.isEmpty else { return "(nothing)" }
        func n(_ pattern: String) -> Int { (try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)).numberOfMatches(in: t, range: NSRange(t.startIndex..., in: t)) }
        return """
        \(sentences.count) sentences; average \(sentences.reduce(0, +) / sentences.count) words, shortest tenth up to \(sentences[sentences.count / 10]), \
        longest tenth from \(sentences[sentences.count * 9 / 10]). Em dashes: \(n("—|---")). Semicolons: \(n(";")). Colons: \(n(":")). Brackets: \(n("\\("))). \
        Exclamation marks: \(n("\\p{L}{2}!(?:\\s|$)")). Questions: \(n("\\?")). “I/ik”: \(n("\\b(I|ik)\\b")). “we/wij”: \(n("\\b(we|wij)\\b")). “you/je/men/one”: \(n("\\b(you|je|men|one)\\b")).
        """
    }

    // MARK: Prompt

    /// Paragraphs of the author that resemble the passage being written.
    private func examples(for passage: String, count: Int, maxLength: Int) -> [String] {
        let all = samples.flatMap(\.paragraphs)
        guard !all.isEmpty, count > 0 else { return [] }
        if index == nil { index = SearchIndex(all) }
        var ids = index!.search(passage, limit: count).map(\.id)
        for i in all.indices where ids.count < count && !ids.contains(i) { ids.append(i) }
        return ids.prefix(count).map { String(all[$0].prefix(maxLength)) }
    }

    static let plain = """
    Write like a careful human author: concrete nouns and plain verbs, one claim per sentence, varied sentence length. \
    No filler ("it is important to note"), no inflated importance ("plays a crucial role", "a testament to"), no "not only… but also", \
    no tacked-on "-ing" commentary at the end of a sentence, no stacked "Moreover/Furthermore", no em dashes, no closing summary sentence. \
    Say less rather than pad.
    """

    /// The style part of a system prompt. `brief` is for autocomplete, where every token costs time.
    func prompt(for passage: String, brief: Bool = false, small: Bool = false) -> String {
        var s = ""
        if avoidTells { s += "\n\n" + (brief ? "Use plain, concrete words; no filler and no clichés." : Self.plain) }
        if !guide.isEmpty { s += "\n\nHow this author writes:\n" + guide.prefix(brief || small ? 700 : 3000) }
        if !rules.isEmpty { s += "\n\nThe author's own rules, which win over everything else about style:\n" + rules.prefix(brief ? 400 : 2000) }
        let ex = examples(for: String(passage.suffix(1500)), count: small ? 0 : brief ? 1 : 3, maxLength: brief ? 400 : 900)
        if !ex.isEmpty {
            s += "\n\nText by this author. Copy its voice and rhythm only. Never reuse its sentences, content or facts:\n"
                + ex.map { "<sample>\($0)</sample>" }.joined(separator: "\n")
        }
        return s
    }

    /// Stock phrases, and sentences a model lifted from the samples instead of imitating them.
    func tells(in text: String) -> [AITells.Tell] {
        var out = avoidTells ? AITells.find(in: text, known: known) : []
        guard !samples.isEmpty else { return out }
        let ns = text as NSString, mine = known
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .bySentences) { s, r, _, _ in
            let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.split(separator: " ").count >= 6, mine.localizedCaseInsensitiveContains(t) {
                out.append(AITells.Tell(range: r, phrase: t, hint: "Copied from the author's sample. Leave this sentence out."))
            }
        }
        return out
    }

    /// Asks for the same text without the flagged phrases.
    static func reviseRequest(_ text: String, tells: [AITells.Tell], style: String) -> LLMRequest {
        let system = """
        You edit LaTeX prose. Rewrite only the sentences that contain the listed phrases, so that they read naturally and say the same. \
        Leave every other sentence, all maths, commands, citations, labels, numbers and line breaks exactly as they are. Add no facts. \
        Reply with ONLY the full text, no explanations, no code fences.
        """ + style
        let list = Set(tells.map { "- “\($0.phrase)”: \($0.hint)" }).sorted().joined(separator: "\n")
        return LLMRequest(system: system, turns: [ChatTurn(role: .user, text: "Phrases to remove:\n\(list)\n\nText:\n\(text)")])
    }

    /// Whether a revision kept the maths, citations, references and numbers, and reads better.
    func improves(_ new: String, over old: String) -> Bool {
        guard tells(in: new).count < tells(in: old).count, new.count > old.count / 2, new.count < old.count * 3 / 2 else { return false }
        return Self.fixedParts(new) == Self.fixedParts(old)
    }
    private static let fixed = try! NSRegularExpression(
        pattern: #"(?<!\\)\$[^$]*\$|\\\[[\s\S]*?\\\]|\\(?:label|ref|eqref|cref|cite\w*|begin|end)\*?(?:\[[^\]]*\])*\{[^}]*\}|\d+(?:[.,]\d+)*"#)
    static func fixedParts(_ s: String) -> [String] {
        let ns = s as NSString
        return fixed.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }.sorted()
    }
}
