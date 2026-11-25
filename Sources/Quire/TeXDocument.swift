import SwiftUI
import UniformTypeIdentifiers

nonisolated extension UTType {
    static let tex = UTType(importedAs: "org.tug.tex", conformingTo: .plainText)
    static let bib = UTType(importedAs: "org.tug.bib", conformingTo: .plainText)
    static let latexStyle = UTType(importedAs: "org.tug.sty", conformingTo: .plainText)
}

nonisolated struct TeXDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.tex, .bib, .latexStyle, .plainText]
    static let writableContentTypes: [UTType] = [.tex, .bib, .latexStyle, .plainText]

    var text: String

    init(text: String = TeXDocument.template) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = String(decoding: data, as: UTF8.self)
    }

    /// Posted on the main thread with the written text whenever a document is written (saves and autosaves).
    static let didWrite = Notification.Name("QuireDocumentDidWrite")

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let written = text
        DispatchQueue.main.async { NotificationCenter.default.post(name: TeXDocument.didWrite, object: written) }
        return FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    static let template = #"""
    \documentclass[11pt]{article}
    \usepackage[utf8]{inputenc}
    \usepackage{amsmath, amssymb, amsthm}
    \usepackage{graphicx}
    \usepackage{hyperref}

    \newtheorem{theorem}{Theorem}

    \title{Untitled}
    \author{}
    \date{\today}

    \begin{document}
    \maketitle

    \begin{abstract}
    Start writing here. Press \textbf{Cmd-R} to typeset and \textbf{Cmd-K} to ask AI to write or edit.
    \end{abstract}

    \section{Introduction}
    Euler's identity, $e^{i\pi} + 1 = 0$, links five fundamental constants.

    \begin{theorem}
    For every $n \in \mathbb{N}$,
    \begin{equation}
      \sum_{k=1}^{n} k = \frac{n(n+1)}{2}.
    \end{equation}
    \end{theorem}

    \end{document}

    """#
}
