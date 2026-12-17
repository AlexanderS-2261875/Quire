import Foundation

/// Finds phrases that make text read as machine-written. Plain pattern matching: instant, no model needed,
/// and it never touches maths, comments or command names. English and Dutch.
nonisolated enum AITells {
    struct Tell: Hashable, Sendable {
        var range: NSRange
        var phrase: String
        var hint: String
    }

    private static let rules: [(NSRegularExpression, String)] = {
        let list: [(String, String)] = [
            // English: filler and throat-clearing
            (#"\bit(?:['’]s| is) (?:also )?(?:important|worth|crucial|essential|interesting) (?:to note|noting|to mention|mentioning|to remember|to understand|to recognize) that\b"#, "Drop the announcement and state the point."),
            (#"\bin today['’]s (?:\w+[ -]){0,3}(?:world|age|era|society|landscape)\b"#, "Empty opener. Start with the subject."),
            (#"\bin the (?:realm|world|ever-evolving \w+) of\b"#, "Say “in”."),
            (#"\bwhen it comes to\b"#, "Name the subject directly."),
            (#"\b(?:let['’]s|we will) (?:delve|dive)\b|\bdelv(?:e|es|ed|ing)\b|\bdeep dive\b"#, "Use “look at”, “study” or “examine”."),
            // English: inflated importance
            (#"\bplay(?:s|ed|ing)? an? (?:\w+ )?(?:crucial|vital|pivotal|key|significant|critical|essential|fundamental) role\b"#, "Say what it actually does."),
            (#"\b(?:is|are|stands? as|serves? as) an? (?:\w+ )?testament to\b"#, "Say what it shows."),
            (#"\b(?:rich|intricate|complex|vibrant) tapestry\b"#, "Cliché. Name the parts."),
            (#"\bever-(?:evolving|changing|growing|expanding)\b"#, "Cliché. Say what changes."),
            (#"\b(?:game[- ]chang(?:er|ing)|cutting-edge|groundbreaking|revolutioni[sz](?:e|es|ed|ing)|state-of-the-art solution)\b"#, "Give the concrete improvement."),
            (#"\b(?:unlock|unleash|harness)(?:s|es|ed|ing)? the (?:\w+ )?(?:power|potential)\b"#, "Say what it makes possible."),
            (#"\bpav(?:e|es|ed|ing) the way (?:for|to)\b"#, "Say what follows from it."),
            (#"\b(?:a|an) (?:myriad|plethora|multitude) of\b|\bmyriad\b"#, "Use “many”, or the number."),
            (#"\bshed(?:s|ding)? (?:\w+ )?light on\b"#, "Use “explain” or “show”."),
            (#"\bnavigat(?:e|es|ing) the (?:complexit\w+|landscape|challenges)\b"#, "Use a literal verb."),
            (#"\b(?:seamless(?:ly)?|effortless(?:ly)?)\b"#, "Vague praise. Say what works how."),
            (#"\bleverag(?:e|es|ed|ing)\b|\butili[sz](?:e|es|ed|ing)\b"#, "“Use” is enough."),
            (#"\bunderscor(?:e|es|ed|ing)\b"#, "Use “show”."),
            (#"\bshowcas(?:e|es|ed|ing)\b"#, "Use “show”."),
            // English: sentence shapes
            (#",\s+(?:highlighting|underscoring|emphasi[sz]ing|showcasing|demonstrating|reflecting|illustrating|ensuring|solidifying) (?:the|its|their|how|that)\b"#, "Tacked-on commentary. Cut it or make it a sentence with a claim."),
            (#"\b(?:is|are|was|were)(?:n['’]t| not) (?:just|merely|only|simply) [^.;:!?\n]{2,70}(?:[,;:—–]| ---? )\s*(?:it|they|but|this)\b"#, "The “not just X, but Y” shape. State Y."),
            (#"\bnot only\b[^.;!?\n]{2,90}\bbut also\b"#, "The “not only…, but also” shape. Use “and”."),
            (#"\b(?:in conclusion|in summary|to summarize|overall|ultimately),"#, "The reader can see it is the end. Start with the conclusion itself."),
            // Dutch
            (#"\bhet is (?:ook )?(?:belangrijk|essentieel|cruciaal|interessant|goed) om (?:op te merken|te vermelden|te onthouden|te beseffen|te benadrukken)\b"#, "Laat de aankondiging weg en zeg het punt."),
            (#"\bin de (?:\w+ )?(?:wereld|maatschappij|samenleving) van vandaag\b|\bin (?:het|de) (?:huidige|moderne) (?:digitale )?(?:tijdperk|wereld|landschap)\b"#, "Lege opening. Begin met het onderwerp."),
            (#"\bspe(?:elt|len|elde|elden) (?:hierbij |daarbij )?een (?:\w+ )?(?:cruciale|belangrijke|essentiële|vitale|centrale|sleutel)[ -]?rol\b"#, "Zeg wat het concreet doet."),
            (#"\been (?:breed scala|veelheid|overvloed) aan\b"#, "Gebruik “veel”, of het aantal."),
            (#"\b(?:naadloos|naadloze|moeiteloos|moeiteloze)\b"#, "Vage lof. Zeg wat er hoe werkt."),
            (#"\bniet alleen\b[^.;!?\n]{2,90}\bmaar ook\b"#, "De vorm “niet alleen…, maar ook”. Gebruik “en”."),
            (#"\b(?:duiken (?:we )?dieper|dieper (?:in )?(?:te )?duiken|een duik (?:in|nemen))\b"#, "Gebruik “bekijken” of “onderzoeken”."),
            (#"\bbenadrukt (?:het belang|de noodzaak|hoe)\b|\bonderstreept\b"#, "Gebruik “toont”."),
            (#"\bals het gaat om\b|\bop het gebied van\b"#, "Noem het onderwerp rechtstreeks."),
            (#"\bsteeds (?:veranderende|evoluerende|groeiende)\b"#, "Cliché. Zeg wat er verandert."),
            (#"\b(?:concluderend|kortom|samenvattend|al met al),"#, "De lezer ziet dat dit het einde is. Geef meteen de conclusie."),
            (#"\b(?:baanbrekende?|revolutionaire?|toonaangevende?)\b"#, "Geef de concrete verbetering."),
        ]
        return list.map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }
    }()

    private static let transitions = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[.!?]\s))(?:Furthermore|Moreover|Additionally|Consequently|Notably|Importantly|Bovendien|Daarnaast|Tevens|Verder|Daarenboven),?"#,
        options: [.anchorsMatchLines])
    private static let dashes = try! NSRegularExpression(pattern: #"—|(?<!-)---(?!-)"#)

    /// `known` is the author's own writing: a phrase they use themselves is not a tell.
    static func find(in source: String, known: String = "") -> [Tell] {
        let masked = mask(source)
        let full = NSRange(location: 0, length: (masked as NSString).length)
        let ns = source as NSString
        var out: [Tell] = []
        for (re, hint) in rules {
            let hits = re.matches(in: masked, range: full)
            guard !hits.isEmpty else { continue }
            if !known.isEmpty, re.firstMatch(in: known, range: NSRange(known.startIndex..., in: known)) != nil { continue }
            out += hits.map { Tell(range: $0.range, phrase: ns.substring(with: $0.range), hint: hint) }
        }
        // one “moreover” is fine; a text strung together with them is not
        let words = masked.split(whereSeparator: \.isWhitespace).count
        let t = transitions.matches(in: masked, range: full)
        if t.count >= 2, t.count * 80 > words {
            out += t.map { Tell(range: $0.range, phrase: ns.substring(with: $0.range), hint: "Too many linking adverbs. Let the order of the sentences do the work.") }
        }
        let d = dashes.matches(in: masked, range: full)
        if d.count >= 2, d.count * 120 > words {
            out += d.map { Tell(range: $0.range, phrase: ns.substring(with: $0.range), hint: "Many em dashes. Use a comma, a full stop or brackets.") }
        }
        // overlapping rules: keep the first one
        var kept: [Tell] = []
        for x in out.sorted(by: { $0.range.location < $1.range.location })
        where kept.last.map({ NSMaxRange($0.range) <= x.range.location }) ?? true { kept.append(x) }
        return kept
    }

    private static let hidden = try! NSRegularExpression(pattern:
        #"(?<!\\)%[^\n]*|\$\$[\s\S]*?\$\$|(?<!\\)\$[^$]*\$|\\\[[\s\S]*?\\\]|\\\([\s\S]*?\\\)|\\begin\{(equation|align|gather|multline|verbatim|lstlisting|tikzpicture|minted)\*?\}[\s\S]*?\\end\{\1\*?\}|\\(?:label|ref|eqref|cref|cite\w*|url|includegraphics|usepackage|input|include)\*?(?:\[[^\]]*\])*\{[^}]*\}|\\[a-zA-Z@]+"#)

    /// Blanks out everything that isn't prose, keeping the length so ranges still fit the source.
    static func mask(_ s: String) -> String {
        let m = NSMutableString(string: s)
        for h in hidden.matches(in: s, range: NSRange(location: 0, length: m.length)).reversed() {
            m.replaceCharacters(in: h.range, with: String(repeating: " ", count: h.range.length))
        }
        return m as String
    }

    /// The sentence around a range, for showing or rewriting a finding.
    static func sentence(around r: NSRange, in s: String) -> String {
        let ns = s as NSString
        let stops = CharacterSet(charactersIn: ".!?\n")
        var a = r.location, b = min(NSMaxRange(r), ns.length)
        while a > 0, r.location - a < 250, let u = UnicodeScalar(ns.character(at: a - 1)), !stops.contains(u) { a -= 1 }
        while b < ns.length, b - r.location < 350 {
            let u = UnicodeScalar(ns.character(at: b))
            b += 1
            if let u, stops.contains(u) { break }
        }
        return ns.substring(with: NSRange(location: a, length: b - a)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
