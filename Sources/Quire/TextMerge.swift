import AppKit

/// Line and word differences between two versions of a text, and a three-way merge.
nonisolated enum TextMerge {
    /// Tokens `old` of the first text were replaced by tokens `new` of the second.
    struct Hunk { var old: Range<Int>; var new: Range<Int> }
    struct Edit: Equatable { var range: NSRange; var text: String }
    struct Merged { var text: String; var conflicts: Int }

    private static func lines(_ s: String) -> [Substring] {
        // split on UTF-8 newlines: "\r\n" is one Character in Swift and must stay intact
        var out: [Substring] = []
        var start = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            let next = s.index(after: i)
            if s[i].isNewline { out.append(s[start..<next]); start = next }
            i = next
        }
        if start < s.endIndex { out.append(s[start...]) }
        return out
    }

    /// Words, runs of spaces, and single other characters.
    private static func words(_ s: String) -> [Substring] {
        var out: [Substring] = []
        var start = s.startIndex
        func kind(_ c: Character) -> Int { c.isLetter || c.isNumber ? 1 : c == " " || c == "\t" ? 2 : 0 }
        while start < s.endIndex {
            let k = kind(s[start])
            var end = s.index(after: start)
            if k != 0 { while end < s.endIndex, kind(s[end]) == k { end = s.index(after: end) } }
            out.append(s[start..<end])
            start = end
        }
        return out
    }

    static func hunks(_ a: [Substring], _ b: [Substring]) -> [Hunk] {
        var lo = 0
        while lo < a.count, lo < b.count, a[lo] == b[lo] { lo += 1 }
        var ea = a.count, eb = b.count
        while ea > lo, eb > lo, a[ea - 1] == b[eb - 1] { ea -= 1; eb -= 1 }
        if lo == ea && lo == eb { return [] }
        // a rewrite of nearly everything: one block, instead of a slow search for crumbs in common
        guard ea > lo, eb > lo, (ea - lo) + (eb - lo) < 8000 else { return [Hunk(old: lo..<ea, new: lo..<eb)] }
        var removed = [Bool](repeating: false, count: ea - lo), inserted = [Bool](repeating: false, count: eb - lo)
        for c in Array(b[lo..<eb]).difference(from: Array(a[lo..<ea])) {
            switch c {
            case .remove(let o, _, _): removed[o] = true
            case .insert(let o, _, _): inserted[o] = true
            }
        }
        var out: [Hunk] = []
        var i = 0, j = 0
        while i < removed.count || j < inserted.count {
            let i0 = i, j0 = j
            while i < removed.count, removed[i] { i += 1 }
            while j < inserted.count, inserted[j] { j += 1 }
            if i > i0 || j > j0 { out.append(Hunk(old: lo + i0..<lo + i, new: lo + j0..<lo + j)) } else { i += 1; j += 1 }
        }
        return out
    }

    /// The smallest replacements that turn `old` into `new`, in order, with ranges in `old`.
    static func edits(from old: String, to new: String) -> [Edit] {
        func run(_ a: [Substring], _ b: [Substring], at start: Int, refine: Bool) -> [Edit] {
            var out: [Edit] = []
            var offset = start, i = 0
            for h in hunks(a, b) {
                while i < h.old.lowerBound { offset += a[i].utf16.count; i += 1 }
                let x = a[h.old].joined(), y = b[h.new].joined()
                if refine, !h.old.isEmpty, !h.new.isEmpty { out += run(words(x), words(y), at: offset, refine: false) }
                else { out.append(Edit(range: NSRange(location: offset, length: x.utf16.count), text: y)) }
                offset += x.utf16.count
                i = h.old.upperBound
            }
            return out
        }
        return run(lines(old), lines(new), at: 0, refine: true)
    }

    /// Where a position in the old text ends up after the edits.
    static func map(_ location: Int, through edits: [Edit]) -> Int {
        var shift = 0
        for e in edits {
            if NSMaxRange(e.range) <= location, e.range.length > 0 || e.range.location < location { shift += e.text.utf16.count - e.range.length }
            else if e.range.location < location { return e.range.location + shift + min(location - e.range.location, e.text.utf16.count) }
            else { break }
        }
        return location + shift
    }

    /// Combines two sets of changes to `base`. Changes to different lines, or to different parts of a line, are both kept.
    /// Where both changed the same words, `theirs` wins unless `preferMine`.
    static func merge(base: String, mine: String, theirs: String, preferMine: Bool = false) -> Merged {
        if mine == theirs || theirs == base { return Merged(text: mine, conflicts: 0) }
        if mine == base { return Merged(text: theirs, conflicts: 0) }
        return merge(lines(base), lines(mine), lines(theirs), byWord: false, preferMine: preferMine)
    }

    private static func merge(_ base: [Substring], _ mine: [Substring], _ theirs: [Substring], byWord: Bool, preferMine: Bool) -> Merged {
        let m = hunks(base, mine), t = hunks(base, theirs)
        // within a line, changes a few words apart belong to the same phrase
        let gap = byWord ? 4 : 0
        var out = "", conflicts = 0, at = 0, i = 0, j = 0
        var dm = 0, dt = 0 // how far each side has shifted against base
        while i < m.count || j < t.count {
            let start = min(i < m.count ? m[i].old.lowerBound : .max, j < t.count ? t[j].old.lowerBound : .max)
            var end = start
            let i0 = i, j0 = j, dm0 = dm, dt0 = dt
            while true {
                // a hunk joins the group when it overlaps or touches what the other side did
                if i < m.count, m[i].old.lowerBound <= end + (j > j0 ? gap : 0), i == i0 || j > j0 || m[i].old.lowerBound < end || m[i].old.lowerBound == start {
                    end = max(end, m[i].old.upperBound); dm = m[i].new.upperBound - m[i].old.upperBound; i += 1
                } else if j < t.count, t[j].old.lowerBound <= end + (i > i0 ? gap : 0) {
                    end = max(end, t[j].old.upperBound); dt = t[j].new.upperBound - t[j].old.upperBound; j += 1
                } else { break }
            }
            out += base[at..<start].joined()
            let x = mine[(start + dm0)..<(end + dm)].joined(), y = theirs[(start + dt0)..<(end + dt)].joined()
            if j == j0 || x == y { out += x } else if i == i0 { out += y } else if !byWord {
                let sub = merge(words(base[start..<end].joined()), words(x), words(y), byWord: true, preferMine: preferMine)
                out += sub.text
                conflicts += sub.conflicts
            } else {
                out += preferMine ? x : y
                conflicts += 1
            }
            at = end
        }
        out += base[at...].joined()
        return Merged(text: out, conflicts: conflicts)
    }
}

/// Reports files written, replaced or renamed in some folders, whichever program did it.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private(set) var folders: [String] = []
    private let changed: ([String]) -> Void

    init(changed: @escaping ([String]) -> Void) { self.changed = changed }

    func watch(_ paths: [String]) {
        let paths = Array(Set(paths)).sorted()
        guard paths != folders else { return }
        stop()
        folders = paths
        guard !paths.isEmpty else { return }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            // the stream runs on the main queue
            MainActor.assumeIsolated { Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().changed(list) }
        }
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer
        guard let s = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                          0.04, FSEventStreamCreateFlags(flags)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
        folders = []
    }

    isolated deinit { stop() }

    /// FSEvents reports real paths, e.g. /private/tmp for /tmp.
    nonisolated static func realPath(_ url: URL) -> String {
        guard let p = realpath(url.path, nil) else {
            // the file may be missing for a moment while it is being replaced
            guard let d = realpath(url.deletingLastPathComponent().path, nil) else { return url.path }
            defer { free(d) }
            return String(cString: d) + "/" + url.lastPathComponent
        }
        defer { free(p) }
        return String(cString: p)
    }
}

/// Calls back right before any NSDocument saves or autosaves. SwiftUI hides its document class, so this wraps the two
/// public NSDocument methods that start a save. Without it, a save in the instant after another program wrote the file
/// ends in the system's “changed by another application” dialog.
enum SaveHook {
    /// The flag is true when the author asked for it (⌘S), false for an autosave.
    static var willSave: ((NSDocument, Bool) -> Void)?
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let save = #selector(NSDocument.save(withDelegate:didSave:contextInfo:))
        if let m = class_getInstanceMethod(NSDocument.self, save) {
            typealias F = @convention(c) (NSDocument, Selector, AnyObject?, Selector?, UnsafeMutableRawPointer?) -> Void
            let original = unsafeBitCast(method_getImplementation(m), to: F.self)
            let block: @convention(block) (NSDocument, AnyObject?, Selector?, UnsafeMutableRawPointer?) -> Void = { doc, target, done, info in
                willSave?(doc, true)
                original(doc, save, target, done, info)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        let auto = #selector(NSDocument.autosave(withImplicitCancellability:completionHandler:))
        if let m = class_getInstanceMethod(NSDocument.self, auto) {
            typealias F = @convention(c) (NSDocument, Selector, Bool, AnyObject) -> Void
            let original = unsafeBitCast(method_getImplementation(m), to: F.self)
            let block: @convention(block) (NSDocument, Bool, AnyObject) -> Void = { doc, implicit, done in
                willSave?(doc, false)
                original(doc, auto, implicit, done)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }
}
