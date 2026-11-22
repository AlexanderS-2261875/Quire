import Foundation
import CryptoKit

enum Engine: String, CaseIterable, Identifiable, Codable {
    case pdflatex, xelatex, lualatex
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pdflatex: "pdfLaTeX"
        case .xelatex: "XeLaTeX"
        case .lualatex: "LuaLaTeX"
        }
    }
    var latexmkFlag: String {
        switch self {
        case .pdflatex: "-pdf"
        case .xelatex: "-pdfxe"
        case .lualatex: "-pdflua"
        }
    }
}

struct Issue: Identifiable, Hashable {
    enum Kind: Int { case error = 0, warning = 1, badbox = 2 }
    let id = UUID()
    var kind: Kind
    var message: String
    var line: Int?
    var file: String?
    /// The issue is in the open document (and not in an included file).
    var inCurrentFile: Bool
    /// Source text TeX quoted (e.g. a runaway argument), used to find the line when TeX gives none.
    var excerpt: String? = nil
}

struct CompileResult {
    var pdfURL: URL?
    var issues: [Issue]
    var log: String
    var duration: TimeInterval
    var succeeded: Bool
}

/// Paths to the TeX binaries. GUI apps don't inherit the shell PATH, so look in the usual places.
nonisolated enum TeX {
    static let searchPaths = ["/Library/TeX/texbin", "/usr/local/texlive/2025/bin/universal-darwin",
                              "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    static var path: String { (searchPaths + [ProcessInfo.processInfo.environment["PATH"] ?? ""]).joined(separator: ":") }
    static func find(_ tool: String) -> String? {
        searchPaths.map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Runs latexmk on a snapshot of the editor buffer, so the preview follows what you type
/// without saving. The snapshot lives in a per-document cache folder; TeX runs with the
/// document's own folder as working directory, so \input, images and .bib files resolve.
final class Compiler {
    private var process: Process?

    static func cacheDir(for fileURL: URL?, untitledID: UUID) -> URL {
        let key = fileURL?.path ?? untitledID.uuidString
        let hash = SHA256.hash(data: Data(key.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Quire/\(hash)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// The document's folder and up to two parents, stopping before the home folder or the disk root.
    static func searchDirs(from dir: URL) -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        var dirs: [URL] = []
        var d = dir.standardizedFileURL
        for _ in 0..<3 {
            guard d.path != home, d.path != "/", d.path != "/Users" else { break }
            dirs.append(d)
            d = d.deletingLastPathComponent()
        }
        return dirs.isEmpty ? [dir] : dirs
    }

    func cancel() {
        if let p = process, p.isRunning { p.terminate() }
        process = nil
    }

    /// - Parameters:
    ///   - text: the buffer to typeset (ignored when `rootOnDisk` is given)
    ///   - rootOnDisk: a `% !TEX root` main file to typeset from disk instead
    func compile(text: String, fileURL: URL?, untitledID: UUID, engine: Engine,
                 rootOnDisk: URL?) async -> CompileResult {
        cancel()
        let start = Date()
        let cache = Self.cacheDir(for: fileURL, untitledID: untitledID)
        let jobName = (rootOnDisk ?? fileURL)?.deletingPathExtension().lastPathComponent ?? "untitled"
        let source: URL
        if let rootOnDisk {
            source = rootOnDisk
        } else {
            source = cache.appendingPathComponent("\(jobName).tex")
            try? Data(text.utf8).write(to: source)
        }
        let workDir = (rootOnDisk ?? fileURL)?.deletingLastPathComponent() ?? cache

        guard let latexmk = TeX.find("latexmk") else {
            return CompileResult(pdfURL: nil, issues: [Issue(kind: .error,
                message: "latexmk was not found. Install MacTeX (tug.org/mactex) or BasicTeX.", inCurrentFile: false)],
                log: "", duration: 0, succeeded: false)
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: latexmk)
        p.arguments = [engine.latexmkFlag, "-f", "-g", "-interaction=nonstopmode", "-file-line-error",
                       "-synctex=1", "-outdir=\(cache.path)", "-jobname=\(jobName)", source.path]
        p.currentDirectoryURL = workDir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = TeX.path
        // let TeX find files next to the document even though the snapshot lives in the cache,
        // and shared styles kept a level or two up (notes/mystyle.sty used from notes/lecture01/)
        // Relative to the working directory: TeX's path lookup breaks on folder names with commas.
        let levels = Self.searchDirs(from: workDir).count
        let relative = [".", "..", "../.."].prefix(levels).joined(separator: ":") + ":"
        env["TEXINPUTS"] = relative
        // bibtex may run from the output folder, so give it the absolute folder too
        env["BIBINPUTS"] = "\(workDir.path):" + relative
        env["max_print_line"] = "10000"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        process = p

        let output: String = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { try p.run() } catch {
                    cont.resume(returning: "Could not start latexmk: \(error.localizedDescription)")
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
        let cancelled = process !== p
        if !cancelled { process = nil }

        let logURL = cache.appendingPathComponent("\(jobName).log")
        let log = (try? String(contentsOf: logURL, encoding: .utf8))
            ?? (try? String(contentsOf: logURL, encoding: .isoLatin1)) ?? output
        let pdf = cache.appendingPathComponent("\(jobName).pdf")
        let currentName = fileURL?.lastPathComponent ?? source.lastPathComponent
        var issues = LogParser.parse(log, currentFile: rootOnDisk == nil ? source.lastPathComponent : currentName)
        if issues.isEmpty && p.terminationStatus != 0 && !cancelled && !FileManager.default.fileExists(atPath: pdf.path) {
            issues = [Issue(kind: .error, message: output.split(separator: "\n").suffix(4).joined(separator: " "),
                            inCurrentFile: false)]
        }
        if issues.isEmpty, !FileManager.default.fileExists(atPath: pdf.path), !cancelled,
           log.contains("no output PDF file produced") {
            issues = [Issue(kind: .error, message: "TeX stopped without producing a PDF. See the log.", inCurrentFile: false)]
        }
        let ok = !issues.contains { $0.kind == .error }
        return CompileResult(pdfURL: FileManager.default.fileExists(atPath: pdf.path) ? pdf : nil,
                             issues: issues, log: log, duration: Date().timeIntervalSince(start), succeeded: ok)
    }
}

enum LogParser {
    static func parse(_ log: String, currentFile: String) -> [Issue] {
        var issues: [Issue] = []
        var seen = Set<String>()
        let lines = log.components(separatedBy: .newlines)
        let fileLine = try! NSRegularExpression(pattern: #"^(.*?\.(?:tex|sty|cls|bib|ltx|dtx)):(\d+): (.*)$"#)
        let onLine = try! NSRegularExpression(pattern: #"on input line (\d+)"#)
        let linesRange = try! NSRegularExpression(pattern: #"at lines (\d+)--(\d+)"#)

        func add(_ i: Issue) {
            let key = "\(i.kind)|\(i.line ?? -1)|\(i.message)"
            if seen.insert(key).inserted { issues.append(i) }
        }
        func firstInt(_ re: NSRegularExpression, _ s: String) -> Int? {
            guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                  let r = Range(m.range(at: 1), in: s) else { return nil }
            return Int(s[r])
        }

        var i = 0
        while i < lines.count {
            let line = lines[i]
            let ns = NSRange(line.startIndex..., in: line)
            if let m = fileLine.firstMatch(in: line, range: ns),
               let fr = Range(m.range(at: 1), in: line), let lr = Range(m.range(at: 2), in: line),
               let mr = Range(m.range(at: 3), in: line) {
                let file = String(line[fr])
                var msg = String(line[mr])
                // follow-ups of the real error, not errors of their own
                if msg.hasPrefix("Emergency stop") || msg.contains("==> Fatal error occurred") { i += 1; continue }
                // the next lines often hold the context ("l.12 \foo")
                if i + 1 < lines.count, lines[i + 1].hasPrefix("l.") == false, msg.hasSuffix(".") == false,
                   !lines[i + 1].isEmpty, lines[i + 1].count < 120 {
                    msg += " " + lines[i + 1].trimmingCharacters(in: .whitespaces)
                }
                add(Issue(kind: .error, message: msg, line: Int(line[lr]), file: file,
                          inCurrentFile: (file as NSString).lastPathComponent == currentFile))
            } else if line.hasPrefix("! ") || line.hasPrefix("!  ==>") {
                // errors without -file-line-error formatting (e.g. from packages)
                let msg = String(line.drop { $0 == "!" || $0 == " " })
                if msg.hasPrefix("Emergency stop") || msg.hasPrefix("==> Fatal error") { i += 1; continue }
                var lineNo: Int?
                for j in (i + 1)..<min(i + 12, lines.count) where lines[j].hasPrefix("l.") {
                    lineNo = Int(lines[j].dropFirst(2).prefix { $0.isNumber }); break
                }
                var excerpt: String?
                if i >= 2, lines[i - 2].hasPrefix("Runaway argument") {
                    excerpt = lines[i - 1].replacingOccurrences(of: "\\ETC.", with: "")
                }
                add(Issue(kind: .error, message: msg, line: lineNo, file: nil, inCurrentFile: true, excerpt: excerpt))
            } else if line.contains("Warning:") && (line.hasPrefix("LaTeX") || line.hasPrefix("Package") || line.hasPrefix("Class")) {
                var msg = line
                var j = i + 1
                while j < lines.count, !lines[j].isEmpty, lines[j].hasPrefix("(") || lines[j].hasPrefix(" "), j < i + 6 {
                    msg += " " + lines[j].trimmingCharacters(in: .whitespaces); j += 1
                }
                if let r = msg.range(of: "Warning: ") { msg = String(msg[r.upperBound...]) }
                if msg.hasPrefix("Label(s) may have changed") || msg.contains("Rerun to get") { i += 1; continue }
                add(Issue(kind: .warning, message: msg, line: firstInt(onLine, msg), file: nil, inCurrentFile: true))
            } else if line.hasPrefix("Overfull") || line.hasPrefix("Underfull") {
                add(Issue(kind: .badbox, message: line, line: firstInt(linesRange, line), file: nil, inCurrentFile: true))
            }
            i += 1
        }
        return issues.sorted { ($0.kind.rawValue, $0.line ?? .max) < ($1.kind.rawValue, $1.line ?? .max) }
    }
}
