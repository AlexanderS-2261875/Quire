import SwiftUI

/// A word-level diff of an AI edit, shown inline: removed words struck through in red, new words in green.
enum DiffText {
    private static func tokens(_ s: String) -> [String] {
        // runs of letters/digits (a \command counts as one word), runs of whitespace, single punctuation
        enum Kind { case word, space, punct }
        var out: [String] = []
        var cur = ""
        var curKind: Kind?
        for ch in s {
            let kind: Kind = ch.isWhitespace ? .space
                : (ch.isLetter || ch.isNumber || (ch == "\\" && curKind != .word)) ? .word : .punct
            if kind == .punct || kind != curKind {
                if !cur.isEmpty { out.append(cur) }
                cur = ""
            }
            cur.append(ch)
            curKind = kind == .punct ? nil : kind
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    static func attributed(old: String, new: String) -> AttributedString {
        let a = tokens(old), b = tokens(new)
        guard a.count * b.count < 4_000_000 else { return AttributedString(new) }
        let diff = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let o, _, _): removed.insert(o)
            case .insert(let o, _, _): inserted.insert(o)
            }
        }
        var out = AttributedString()
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                var s = AttributedString(a[i])
                s.foregroundColor = .red
                s.strikethroughStyle = .single
                s.backgroundColor = .red.opacity(0.1)
                out += s; i += 1
            } else if j < b.count, inserted.contains(j) {
                var s = AttributedString(b[j])
                s.foregroundColor = .green
                s.backgroundColor = .green.opacity(0.12)
                out += s; j += 1
            } else {
                if j < b.count { out += AttributedString(b[j]) }
                i += 1; j += 1
            }
        }
        return out
    }
}
