import AppKit

/// Regex-based LaTeX syntax colouring. Fast enough to re-run over a whole document on every edit.
enum Highlighter {
    struct Theme {
        static let text = NSColor.textColor
        static let command = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.99, green: 0.47, blue: 0.66, alpha: 1)
                                                            : NSColor(srgbRed: 0.68, green: 0.1, blue: 0.42, alpha: 1) }
        static let structure = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.45, green: 0.72, blue: 1, alpha: 1)
                                                              : NSColor(srgbRed: 0.05, green: 0.36, blue: 0.8, alpha: 1) }
        static let env = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 1, green: 0.67, blue: 0.35, alpha: 1)
                                                        : NSColor(srgbRed: 0.72, green: 0.38, blue: 0, alpha: 1) }
        static let math = NSColor(name: nil) { $0.isDark ? NSColor(srgbRed: 0.42, green: 0.85, blue: 0.75, alpha: 1)
                                                         : NSColor(srgbRed: 0, green: 0.5, blue: 0.45, alpha: 1) }
        static let comment = NSColor.secondaryLabelColor.withAlphaComponent(0.8)
        static let special = NSColor.systemOrange
        static let bracket = NSColor.tertiaryLabelColor
    }

    static let rules: [(NSRegularExpression, NSColor, Bool)] = {
        func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
        return [
            // inline and display math (commands inside keep their own colour below)
            (re(#"\$\$[\s\S]*?\$\$|(?<!\\)\$(?:\\.|[^$\\\n])+\$|\\\[[\s\S]*?\\\]|\\\([\s\S]*?\\\)"#), Theme.math, false),
            (re(#"[{}\[\]]"#), Theme.bracket, false),
            (re(#"[&~^_#]"#), Theme.special, false),
            (re(#"\\(?:[a-zA-Z@]+\*?|.)"#), Theme.command, false),
            (re(#"\\(?:part|chapter|section|subsection|subsubsection|paragraph|title|maketitle|tableofcontents|documentclass|usepackage)\*?\b"#),
             Theme.structure, true),
            (re(#"(?<=\\begin\{|\\end\{)[^}]*"#), Theme.env, false),
            (re(#"\\(?:begin|end)\b"#), Theme.env, true),
            (re(#"(?<!\\)%.*$"#), Theme.comment, false),
        ]
    }()

    static func apply(to storage: NSTextStorage, font: NSFont, bold: NSFont) {
        let full = NSRange(location: 0, length: storage.length)
        let s = storage.string
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: Theme.text, range: full)
        storage.addAttribute(.font, value: font, range: full)
        for (regex, color, isBold) in rules {
            regex.enumerateMatches(in: s, range: full) { m, _, _ in
                guard let r = m?.range else { return }
                storage.addAttribute(.foregroundColor, value: color, range: r)
                if isBold { storage.addAttribute(.font, value: bold, range: r) }
            }
        }
        storage.endEditing()
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

/// Commands, environments and snippets offered by completion. `{}` marks where the caret goes.
enum LaTeXVocabulary {
    static let commands: [String] = [
        "section{}", "subsection{}", "subsubsection{}", "paragraph{}", "chapter{}", "part{}",
        "section*{}", "subsection*{}",
        "textbf{}", "textit{}", "emph{}", "underline{}", "texttt{}", "textsc{}", "textsf{}", "textrm{}",
        "label{}", "ref{}", "eqref{}", "pageref{}", "cite{}", "citep{}", "citet{}", "autoref{}", "cref{}", "Cref{}",
        "footnote{}", "url{}", "href{}{}", "includegraphics[width=\\linewidth]{}", "caption{}", "centering",
        "begin{}", "end{}", "item", "usepackage{}", "documentclass{}", "newcommand{}{}", "renewcommand{}{}",
        "input{}", "include{}", "bibliography{}", "bibliographystyle{}", "printbibliography", "addbibresource{}",
        "maketitle", "tableofcontents", "title{}", "author{}", "date{}", "today", "newpage", "clearpage",
        "noindent", "vspace{}", "hspace{}", "medskip", "bigskip", "smallskip", "linewidth", "textwidth",
        "frac{}{}", "dfrac{}{}", "tfrac{}{}", "sqrt{}", "sum_{}^{}", "prod_{}^{}", "int_{}^{}", "iint", "oint",
        "lim_{}", "infty", "partial", "nabla", "cdot", "cdots", "ldots", "vdots", "ddots", "times", "div", "pm", "mp",
        "leq", "geq", "neq", "approx", "equiv", "sim", "simeq", "propto", "subset", "subseteq", "supset", "in", "notin",
        "cup", "cap", "setminus", "emptyset", "forall", "exists", "neg", "land", "lor", "implies", "iff",
        "to", "mapsto", "rightarrow", "leftarrow", "Rightarrow", "Leftarrow", "Leftrightarrow", "longrightarrow",
        "alpha", "beta", "gamma", "delta", "epsilon", "varepsilon", "zeta", "eta", "theta", "vartheta", "iota", "kappa",
        "lambda", "mu", "nu", "xi", "pi", "rho", "sigma", "tau", "upsilon", "phi", "varphi", "chi", "psi", "omega",
        "Gamma", "Delta", "Theta", "Lambda", "Xi", "Pi", "Sigma", "Phi", "Psi", "Omega",
        "mathbb{}", "mathcal{}", "mathrm{}", "mathbf{}", "mathit{}", "mathsf{}", "mathfrak{}", "boldsymbol{}",
        "operatorname{}", "text{}", "hat{}", "bar{}", "tilde{}", "vec{}", "dot{}", "ddot{}", "overline{}", "underbrace{}_{}",
        "left(", "right)", "left[", "right]", "left\\{", "right\\}", "langle", "rangle", "lfloor", "rfloor", "lceil", "rceil",
        "binom{}{}", "quad", "qquad", "displaystyle", "limits", "nonumber", "notag", "tag{}",
        "hline", "toprule", "midrule", "bottomrule", "multicolumn{}{}{}", "cline{}",
        "textcolor{}{}", "colorbox{}{}", "small", "footnotesize", "large", "Large", "LARGE", "huge",
    ]

    static let environments: [String] = [
        "document", "abstract", "itemize", "enumerate", "description", "equation", "equation*", "align", "align*",
        "gather", "gather*", "multline", "split", "cases", "matrix", "pmatrix", "bmatrix", "vmatrix",
        "figure", "table", "tabular", "center", "minipage", "theorem", "lemma", "proof", "definition", "corollary",
        "proposition", "remark", "example", "quote", "quotation", "verbatim", "lstlisting", "minted", "tikzpicture",
        "frame", "columns", "column", "thebibliography", "array", "subfigure", "wrapfigure",
    ]

    static let packages: [String] = [
        "amsmath", "amssymb", "amsthm", "mathtools", "graphicx", "hyperref", "cleveref", "geometry", "booktabs",
        "siunitx", "xcolor", "tikz", "pgfplots", "biblatex", "natbib", "listings", "minted", "enumitem", "caption",
        "subcaption", "float", "fontspec", "babel", "csquotes", "microtype", "lmodern", "inputenc", "fontenc",
        "algorithm2e", "algorithmicx", "algpseudocode", "fancyhdr", "titlesec", "multirow", "tabularx", "longtable",
    ]
}
