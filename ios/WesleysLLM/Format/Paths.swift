import Foundation

// A session's folder, and what its steps were given: the files they name can be opened from a reply.
struct Place: Equatable, Sendable {
    var folder = "", steps = 0, inputs: [String] = []
    static func == (a: Place, b: Place) -> Bool { a.folder == b.folder && a.steps == b.steps }
}

// Where a session's folder is on the PC isn't shown: a file in it goes by its path from there, and the rest
// of the PC user's own folder is ~. The same rules as shortPaths in Resources/web/render.js, which does
// this for the replies themselves.
@MainActor enum Paths {
    private struct Rules { let folder: NSRegularExpression?, home: NSRegularExpression?, slug: NSRegularExpression?, name: String }
    private static var made: (cwd: String, rules: Rules)?
    private static var cwd: String { Store.shared.chat.map { $0.kind == "code" ? $0.cwd : "" } ?? "" }

    static var place: Place { Store.shared.chat.map { place(of: $0, Store.shared.messages) } ?? Place() }
    // Also for a chat that is being opened, which isn't the store's yet.
    static func place(of c: Chat, _ messages: [Message]) -> Place {
        guard c.kind == "code" else { return Place() }
        let steps = messages.reduce(0) { $0 + ($1.blocks?.count ?? 0) }
        if let p = last, p.chat == c.id, p.place.steps == steps { return p.place }
        var inputs: [String] = []
        for m in messages { for b in m.blocks ?? [] where b.kind == .tool { for k in ["file_path", "command", "filename"] { if let s = b.input?.str(k) { inputs.append(s) } } } }
        let p = Place(folder: c.cwd, steps: steps, inputs: inputs)
        last = (c.id, p)
        return p
    }
    private static var last: (chat: String, place: Place)?

    static func short(_ s: String) -> String {
        guard !cwd.isEmpty, !s.isEmpty else { return s }
        let r = rules(cwd)
        var out = s
        if let f = r.folder {
            let all = out as NSString
            for m in f.matches(in: out, range: NSRange(location: 0, length: all.length)).reversed() {
                out = (out as NSString).replacingCharacters(in: m.range, with: m.range(at: 1).location == NSNotFound ? r.name : "")
            }
        }
        return swap(r.slug, swap(r.home, out))
    }
    // Only ~, for a command someone is asked to approve: that keeps saying exactly where.
    static func home(_ s: String) -> String { cwd.isEmpty ? s : swap(rules(cwd).home, s) }
    static func home(of path: String) -> String { path.isEmpty ? path : swap(make(path).home, path) }
    // A reply's Markdown, for Copy: code in a language stays as it is.
    static func reply(_ s: String) -> String {
        guard !cwd.isEmpty else { return s }
        var out: [String] = [], words: [String] = [], fence = "", exact = false
        func flush() { if !words.isEmpty { out.append(exact ? words.joined(separator: "\n") : short(words.joined(separator: "\n"))); words = [] } }
        for l in s.components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces), mark = t.prefix { $0 == "`" }.count >= 3 ? "`" : t.prefix { $0 == "~" }.count >= 3 ? "~" : ""
            if fence.isEmpty, !mark.isEmpty {
                flush()
                fence = String(t.prefix { String($0) == mark })
                exact = !["", "text", "txt", "plaintext"].contains(t.dropFirst(fence.count).trimmingCharacters(in: .whitespaces).lowercased())
                words.append(l)
            } else if !fence.isEmpty, t.hasPrefix(fence), t.allSatisfy({ String($0) == mark }) {
                words.append(l); flush(); fence = ""; exact = false
            } else { words.append(l) }
        }
        flush()
        return out.joined(separator: "\n")
    }

    private static func swap(_ r: NSRegularExpression?, _ s: String) -> String {
        r?.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "~") ?? s
    }
    private static func rules(_ cwd: String) -> Rules {
        if let m = made, m.cwd == cwd { return m.rules }
        let r = make(cwd)
        made = (cwd, r)
        return r
    }
    private static func rule(_ p: String, _ o: NSRegularExpression.Options) -> NSRegularExpression? { try? NSRegularExpression(pattern: p, options: o) }
    private static func make(_ cwd: String) -> Rules {
        var parts = cwd.split { $0 == "/" || $0 == "\\" }.map(String.init)
        let win = parts.first?.range(of: "^[A-Za-z]:$", options: .regularExpression) != nil, sep = #"(?:\\{1,2}|/)"#
        let esc = { (s: String) in NSRegularExpression.escapedPattern(for: s).replacingOccurrences(of: " ", with: "(?: |%20)") }
        let d = win ? String(parts.removeFirst().prefix(1)) : ""
        let root = win ? #"(?:(?:file:/{2,3})?\#(d):|/(?:mnt/)?\#(d)(?=/))"# + sep : "(?:file://)?/"
        let from = #"(?<![\w.])"#, end = #"(?![\w-]|\.\w)"#
        let mine = parts.count > 1 && ["users", "home"].contains(parts[0].lowercased())
        let o: NSRegularExpression.Options = win ? .caseInsensitive : []
        let folder = from + root + parts.map(esc).joined(separator: sep)
        return Rules(
            folder: rule(folder + "(?:(" + sep + ##")(?=[^\s"'<>|*?`)\]])|"## + sep + #"(?=\W|$)|"# + end + ")", o),
            home: !mine ? nil : rule(from + root + parts.prefix(2).map(esc).joined(separator: sep) + end, o),
            slug: !mine || !win ? nil : rule(#"\b[a-z]--"# + parts.prefix(2).map { $0.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression) }.joined(separator: "-") + "(?=-)", .caseInsensitive),
            name: parts.last ?? cwd)
    }
}
