import Foundation
import PDFKit
import NaturalLanguage

/// A piece of a source: small enough to quote in a prompt, with the place it came from.
nonisolated struct Passage: Hashable, Sendable {
    var file: URL
    /// 1-based page for PDFs, nil for text files.
    var page: Int?
    /// 1-based line for text files.
    var line: Int?
    var text: String
    var place: String { file.lastPathComponent + (page.map { ", p. \($0)" } ?? line.map { ", line \($0)" } ?? "") }
}

/// Turns a file into passages. Safe to run off the main thread.
nonisolated enum SourceReader {
    static let extensions: Set<String> = ["pdf", "tex", "md", "txt", "bib", "markdown", "rtf", "docx"]
    static let target = 900

    static func read(_ url: URL) -> [Passage] {
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let doc = PDFDocument(url: url) else { return [] }
            var out: [Passage] = []
            for i in 0..<min(doc.pageCount, 1500) {
                autoreleasepool {
                    let t = (doc.page(at: i)?.string ?? "").replacingOccurrences(of: "-\n", with: "")
                    out += chunks(t).map { Passage(file: url, page: i + 1, text: $0.text) }
                }
            }
            return out
        case "rtf", "docx":
            guard let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else { return [] }
            return chunks(s.string).map { Passage(file: url, line: $0.line, text: $0.text) }
        case "bib":
            guard let s = text(url) else { return [] }
            // one entry per passage
            var line = 1
            var out: [Passage] = []
            for e in s.components(separatedBy: "\n@") {
                let t = e.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.contains("{") { out.append(Passage(file: url, line: line, text: String((t.hasPrefix("@") ? t : "@" + t).prefix(1500)))) }
                line += e.components(separatedBy: "\n").count
            }
            return out
        default:
            guard var s = text(url) else { return [] }
            if url.pathExtension.lowercased() == "tex" {
                // keep the line count, drop comments and the preamble
                s = s.replacingOccurrences(of: #"(?<!\\)%[^\n]*"#, with: "", options: .regularExpression)
                if let r = s.range(of: "\\begin{document}") {
                    s = String(repeating: "\n", count: s[..<r.upperBound].count { $0 == "\n" }) + s[r.upperBound...]
                }
            }
            return chunks(s).map { Passage(file: url, line: $0.line, text: $0.text) }
        }
    }

    private static func text(_ url: URL) -> String? {
        (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1))
    }

    /// Lines gathered up to about `target` characters, breaking at blank lines when possible; the last line is repeated
    /// at the start of the next passage so a sentence across the cut is still found.
    static func chunks(_ s: String) -> [(text: String, line: Int)] {
        var out: [(String, Int)] = []
        var buf: [Substring] = []
        var size = 0, start = 1, n = 0
        func flush() {
            let t = buf.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 25 { out.append((t, start)) }
        }
        for whole in s.split(separator: "\n", omittingEmptySubsequences: false) {
            n += 1
            // a paragraph on a single long line
            var rest = whole
            repeat {
                let part = rest.prefix(target)
                rest = rest.dropFirst(part.count)
                let blank = part.allSatisfy(\.isWhitespace)
                if (blank && size > target / 2) || size + part.count > target + 300 {
                    flush()
                    let keep = blank ? nil : buf.last.map { $0.suffix(200) }
                    buf = keep.map { [$0] } ?? []
                    size = keep?.count ?? 0
                    start = n
                }
                if blank && buf.isEmpty { start = n + 1; continue }
                buf.append(part)
                size += part.count
            } while !rest.isEmpty
        }
        flush()
        return out.map { (text: $0.0, line: $0.1) }
    }
}

/// Keyword search (BM25). Words also match on their first six letters, which covers endings and many words
/// that Dutch and English share (algoritme / algorithm). Maths-heavy text stays searchable, unlike with small embedding models.
nonisolated struct SearchIndex: Sendable {
    private var postings: [String: [(id: Int, tf: Float)]] = [:]
    private var lengths: [Float] = []
    private var average: Float = 1

    private static let stop: Set<String> = Set("""
    the a an of to in is are was were be been and or that this these those it its as at by for from on with we you they he she i not no \
    can will would should may have has had do does than then so if but into over under between about which who what when where how why \
    de het een van en of dat die dit deze is zijn was waren worden wordt in op aan met voor door bij naar om te er niet geen we wij je jij \
    ze zij ook als dan maar uit over onder tussen wat wie waar hoe kan kunnen zal moet heeft hebben had nog al write schrijf paragraph
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count > 1 && !stop.contains($0) }
    }
    private static func stem(_ w: String) -> String? { w.count > 6 ? "~" + w.prefix(6) : w.count == 6 ? "~" + w : nil }

    init(_ texts: [String]) {
        for (id, t) in texts.enumerated() {
            var tf: [String: Float] = [:]
            let ws = Self.words(t)
            for w in ws {
                tf[w, default: 0] += 1
                if let s = Self.stem(w) { tf[s, default: 0] += 1 }
            }
            for (w, n) in tf { postings[w, default: []].append((id, n)) }
            lengths.append(Float(ws.count))
        }
        average = max(lengths.reduce(0, +) / Float(max(lengths.count, 1)), 1)
    }

    /// Best matches first. A passage must share at least two words with a query of three or more.
    func search(_ query: String, limit: Int) -> [(id: Int, score: Float)] {
        let q = Set(Self.words(query))
        guard !q.isEmpty else { return [] }
        let n = Float(lengths.count)
        var score: [Int: Float] = [:]
        var shared: [Int: Int] = [:]
        for w in q {
            var best: [Int: Float] = [:]
            for (term, weight) in [(w, Float(1)), (Self.stem(w) ?? "", Float(0.5))] {
                guard let list = postings[term] else { continue }
                let df = Float(list.count)
                let idf = log(1 + (n - df + 0.5) / (df + 0.5))
                for (id, tf) in list {
                    let s = weight * idf * tf * 2.2 / (tf + 1.2 * (0.25 + 0.75 * lengths[id] / average))
                    best[id] = max(best[id] ?? 0, s)
                }
            }
            for (id, s) in best { score[id, default: 0] += s; shared[id, default: 0] += 1 }
        }
        let need = q.count >= 3 ? 2 : 1
        return score.filter { shared[$0.key]! >= need }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(limit).map { (id: $0.key, score: $0.value) }
    }
}

/// The sources of one document: files and folders the author added, plus readable files next to the document.
@Observable
final class SourceLibrary {
    private struct Stored: Codable { var paths: [String] = []; var includeFolder = true }

    struct Item: Identifiable, Hashable { var id: URL { url }; var url: URL; var passages: Int; var isNeighbour: Bool }

    private(set) var added: [URL] = []
    var includeFolder = true { didSet { if oldValue != includeFolder { save(); refresh() } } }
    private(set) var items: [Item] = []
    private(set) var isIndexing = false
    /// Languages of the sources, most common first, so searches use the right words.
    private(set) var languages: [String] = []

    @ObservationIgnored private var document: URL?
    @ObservationIgnored private var passages: [Passage] = []
    @ObservationIgnored private var index: SearchIndex?
    @ObservationIgnored private var stamp = ""
    @ObservationIgnored private var task: Task<Void, Never>?

    var isEmpty: Bool { items.isEmpty }

    /// Lists are kept per folder, so all chapters of one project share their sources.
    private var key: String? { document?.deletingLastPathComponent().standardizedFileURL.path }

    func open(for url: URL?) {
        document = url
        if let key, let s = AppData.load([String: Stored].self, "sources.json")?[key] {
            added = s.paths.map { URL(fileURLWithPath: $0) }
            includeFolder = s.includeFolder
        } else if !added.isEmpty { save() } // an untitled document got its first file name
        refresh()
    }

    private func save() {
        guard let key else { return } // untitled: kept in memory until the document has a place
        var all = AppData.load([String: Stored].self, "sources.json") ?? [:]
        all[key] = Stored(paths: added.map(\.path), includeFolder: includeFolder)
        AppData.save(all, "sources.json")
    }

    func add(_ urls: [URL]) {
        for u in urls.map(\.standardizedFileURL) where !added.contains(u) { added.append(u) }
        save()
        refresh()
    }
    func remove(_ url: URL) {
        added.removeAll { $0 == url.standardizedFileURL }
        save()
        refresh()
    }

    /// Reads new and changed files in the background. Cheap when nothing changed.
    func refresh() {
        task?.cancel()
        let added = added, document = document?.standardizedFileURL, folder = includeFolder
        let known = stamp
        task = Task {
            let files = await Task.detached { Self.files(added: added, document: document, includeFolder: folder) }.value
            let now = files.map { "\($0.url.path)|\($0.date.timeIntervalSince1970)" }.joined(separator: "\n")
            guard !Task.isCancelled, now != known || index == nil else { return }
            isIndexing = true
            let read = await SourceCache.shared.read(files.map { ($0.url, $0.date) })
            guard !Task.isCancelled else { return }
            let all = read.flatMap { $0 }
            let idx = await Task.detached { SearchIndex(all.map { $0.file.deletingPathExtension().lastPathComponent + " " + $0.text }) }.value
            guard !Task.isCancelled else { return }
            passages = all
            languages = await Task.detached { Self.languages(of: read) }.value
            index = idx
            items = zip(files, read).map { Item(url: $0.url, passages: $1.count, isNeighbour: $0.neighbour) }
            stamp = now
            isIndexing = false
        }
    }

    /// Waits for the reading to finish, so a request right after adding a file sees it.
    func ready() async { refresh(); await task?.value }

    func search(_ query: String, limit: Int) -> [Passage] {
        (index?.search(query, limit: limit) ?? []).map { passages[$0.id] }
    }

    /// A page of a PDF, or the passages around a line of a text file.
    func read(file name: String, at place: Int) -> [Passage] {
        let mine = passages.filter { $0.file.lastPathComponent.localizedCaseInsensitiveCompare(name) == .orderedSame }
        if mine.first?.page != nil { return mine.filter { $0.page == place } }
        guard let i = mine.lastIndex(where: { ($0.line ?? 1) <= max(place, 1) }) else { return Array(mine.prefix(2)) }
        return Array(mine[i..<min(i + 2, mine.count)])
    }

    private nonisolated static func languages(of files: [[Passage]]) -> [String] {
        var count: [String: Int] = [:]
        for f in files {
            let r = NLLanguageRecognizer()
            r.processString(String(f.prefix(6).map(\.text).joined(separator: " ").prefix(4000)))
            if let l = r.dominantLanguage, let name = Locale(identifier: "en").localizedString(forLanguageCode: l.rawValue) { count[name, default: 0] += f.count }
        }
        return count.sorted { $0.value > $1.value }.prefix(3).map(\.key)
    }

    private nonisolated struct Found: Sendable { var url: URL; var date: Date; var neighbour: Bool }

    private nonisolated static func files(added: [URL], document: URL?, includeFolder: Bool) -> [Found] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey, .fileSizeKey]
        var out: [Found] = []
        var seen = Set<String>()
        let own = document?.deletingPathExtension()
        func take(_ u: URL, neighbour: Bool) {
            let url = u.standardizedFileURL
            guard SourceReader.extensions.contains(url.pathExtension.lowercased()), !seen.contains(url.path),
                  // the document itself and its PDF are not sources
                  own == nil || url.deletingPathExtension() != own || url.pathExtension.lowercased() == "bib",
                  let v = try? url.resourceValues(forKeys: Set(keys)), v.isDirectory != true, (v.fileSize ?? 0) < 200_000_000 else { return }
            seen.insert(url.path)
            out.append(Found(url: url, date: v.contentModificationDate ?? .distantPast, neighbour: neighbour))
        }
        for a in added {
            if (try? a.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let e = fm.enumerator(at: a, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                var n = 0
                while let u = e?.nextObject() as? URL, n < 300 { let c = out.count; take(u, neighbour: false); n += out.count - c }
            } else { take(a, neighbour: false) }
        }
        if includeFolder, let dir = document?.deletingLastPathComponent() {
            let near = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            let tex = Set(near.filter { $0.pathExtension.lowercased() == "tex" }.map { $0.deletingPathExtension().lastPathComponent })
            // skip PDFs typeset from a .tex next to them: the same text twice
            for u in near.filter({ $0.pathExtension.lowercased() != "pdf" || !tex.contains($0.deletingPathExtension().lastPathComponent) }).prefix(40) {
                take(u, neighbour: true)
            }
        }
        return out
    }
}

/// Files already read, shared by all windows.
actor SourceCache {
    static let shared = SourceCache()
    private var files: [URL: (Date, [Passage])] = [:]

    func read(_ list: [(URL, Date)]) async -> [[Passage]] {
        let todo = list.filter { files[$0.0]?.0 != $0.1 }
        await withTaskGroup(of: (URL, Date, [Passage]).self) { g in
            for (u, d) in todo { g.addTask { (u, d, SourceReader.read(u)) } }
            for await (u, d, p) in g { files[u] = (d, p) }
        }
        return list.map { files[$0.0]?.1 ?? [] }
    }
}
