import Foundation

/// Jumps between source lines and PDF positions with the `synctex` command-line tool.
nonisolated enum SyncTeX {
    struct PDFSpot { var page: Int; var x: Double; var y: Double; var width: Double; var height: Double }

    nonisolated static func run(_ args: [String]) async -> String {
        guard let tool = TeX.find("synctex") else { return "" }
        return await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: ""); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                cont.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
    }

    private static func fields(_ out: String) -> [[String: String]] {
        var records: [[String: String]] = []
        var cur: [String: String] = [:]
        for line in out.split(separator: "\n") {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = String(line[..<c]), v = String(line[line.index(after: c)...])
            if cur[k] != nil { records.append(cur); cur = [:] }
            cur[k] = v
        }
        if !cur.isEmpty { records.append(cur) }
        return records
    }

    /// PDF point (top-left origin, in PDF points) → source line.
    static func sourceLine(pdf: URL, page: Int, x: Double, y: Double) async -> (file: String, line: Int)? {
        let out = await run(["edit", "-o", "\(page + 1):\(x):\(y):\(pdf.path)"])
        for r in fields(out) {
            if let input = r["Input"], let l = r["Line"].flatMap(Int.init), l > 0 { return (input, l) }
        }
        return nil
    }

    /// Source line → box in the PDF (top-left origin).
    static func pdfSpot(pdf: URL, source: URL, line: Int, column: Int) async -> PDFSpot? {
        let out = await run(["view", "-i", "\(line):\(column):\(source.path)", "-o", pdf.path])
        for r in fields(out) {
            guard let page = r["Page"].flatMap(Int.init), let h = r["h"].flatMap(Double.init),
                  let v = r["v"].flatMap(Double.init), let w = r["W"].flatMap(Double.init),
                  let H = r["H"].flatMap(Double.init) else { continue }
            return PDFSpot(page: page - 1, x: h, y: v - H, width: max(w, 20), height: max(H, 8))
        }
        return nil
    }
}
