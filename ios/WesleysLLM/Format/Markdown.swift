import SwiftUI
import JavaScriptCore

struct Style: OptionSet, Hashable {
    let rawValue: Int
    static let bold = Style(rawValue: 1), italic = Style(rawValue: 2), code = Style(rawValue: 4), strike = Style(rawValue: 8)
    static let sub = Style(rawValue: 16), sup = Style(rawValue: 32), mark = Style(rawValue: 64), kbd = Style(rawValue: 128), under = Style(rawValue: 256)
}

enum Piece: Equatable {
    case text(String, Style, String?)
    case math(String, display: Bool, raw: String)
    case image(String, alt: String, link: String?)
}

indirect enum MdBlock: Equatable {
    case para([Piece])
    case heading(Int, [Piece])
    case code(String, lang: String, file: String)
    case math(String, raw: String)
    case rule
    case quote([MdBlock])
    case list(ordered: Bool, start: Int, loose: Bool, items: [Item])
    case table(align: [String], head: [[Piece]], rows: [[[Piece]]])
    struct Item: Equatable { let check: Int; let blocks: [MdBlock] }

    static func parse(_ j: J) -> MdBlock? {
        switch j.str("t") {
        case "p": return .para(pieces(j["i"]))
        case "h": return .heading(j.int("d") ?? 1, pieces(j["i"]))
        case "code": return .code(j.str("s") ?? "", lang: j.str("lang") ?? "", file: j.str("file") ?? "")
        case "math": return .math(j.str("m") ?? "", raw: j.str("raw") ?? "")
        case "hr": return .rule
        case "quote": return .quote(j.list("b").compactMap(parse))
        case "list": return .list(ordered: j.int("o") == 1, start: j.int("n") ?? 1, loose: j.int("loose") == 1,
                                  items: j.list("items").map { Item(check: $0.int("k") ?? 0, blocks: $0.list("b").compactMap(parse)) })
        case "table":
            let rows = (j["r"] as? [Any])?.map { ($0 as? [Any])?.map(pieces) ?? [] } ?? []
            return .table(align: j.strs("a"), head: (j["h"] as? [Any])?.map(pieces) ?? [], rows: rows)
        default: return nil
        }
    }
    static func pieces(_ v: Any?) -> [Piece] {
        (v as? [Any])?.compactMap { x in
            guard let j = x as? J else { return nil }
            if let s = j.str("s") { return .text(s, Style(rawValue: j.int("f") ?? 0), j.str("l")) }
            if let m = j.str("m") { return .math(m, display: j.int("d") == 1, raw: j.str("raw") ?? m) }
            if let i = j.str("img") { return .image(i, alt: j.str("alt") ?? "", link: j.str("l")) }
            return nil
        } ?? []
    }
    // Every formula in it, to have them drawn before it's shown.
    var formulas: [Formula] {
        func of(_ p: [Piece]) -> [Formula] { p.compactMap { if case .math(let m, let d, _) = $0 { return Formula(tex: m, display: d) } else { return nil } } }
        switch self {
        case .para(let p), .heading(_, let p): return of(p)
        case .math(let m, _): return [Formula(tex: m, display: true)]
        case .quote(let b): return b.flatMap(\.formulas)
        case .list(_, _, _, let items): return items.flatMap { $0.blocks.flatMap(\.formulas) }
        case .table(_, let h, let r): return h.flatMap(of) + r.flatMap { $0.flatMap(of) }
        default: return []
        }
    }
}

struct Paint: Equatable { let text: String, color: Int, style: Int }

// Runs the website's own marked and highlight.js, off the main thread.
actor Formatter {
    static let shared = Formatter()
    private var made: JSContext?
    private var docs: [String: [MdBlock]] = [:]
    private var kept = 0
    private var place = Place()
    private var paints: [String: [Paint]] = [:]
    private var paintKept = 0

    private var js: JSContext {
        if let made { return made }
        let c = JSContext()!
        for name in ["marked.min", "highlight.min", "render"] {
            if let u = Bundle.main.url(forResource: name, withExtension: "js"), let s = try? String(contentsOf: u, encoding: .utf8) { c.evaluateScript(s, withSourceURL: u) }
        }
        made = c
        return c
    }

    func doc(_ text: String, in p: Place, keep: Bool) -> [MdBlock] {
        let key = p.folder.isEmpty ? text : "\(p.folder)|\(p.steps)|\(text)"
        if let d = docs[key] { return d }
        if p != place { js.objectForKeyedSubscript("llmFolder")?.call(withArguments: [p.folder, p.inputs]); place = p }
        guard let s = js.objectForKeyedSubscript("llmMarkdown")?.call(withArguments: [text])?.toString(),
              let a = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [Any] else { return [.para([.text(text, [], nil)])] }
        let d = a.compactMap { ($0 as? J).flatMap(MdBlock.parse) }
        if keep {
            kept += text.count
            if kept > 3_000_000 { docs.removeAll(); kept = text.count }
            docs[key] = d
        }
        return d
    }

    // Colours for code whose language is known; very long blocks stay plain, as on the website.
    func paint(_ code: String, lang: String, keep: Bool) -> [Paint]? {
        guard !lang.isEmpty, code.utf16.count <= 60000 else { return nil }
        let key = lang + ":" + code
        if let p = paints[key] { return p }
        guard let s = js.objectForKeyedSubscript("llmPaint")?.call(withArguments: [code, lang.lowercased()])?.toString(), !s.isEmpty,
              let a = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [Any] else { return nil }
        let p: [Paint] = a.compactMap { x in
            guard let r = x as? [Any], r.count == 3, let t = r[0] as? String else { return nil }
            return Paint(text: t, color: (r[1] as? NSNumber)?.intValue ?? 0, style: (r[2] as? NSNumber)?.intValue ?? 0)
        }
        if keep {
            paintKept += code.count
            if paintKept > 2_000_000 { paints.removeAll(); paintKept = code.count }
            paints[key] = p
        }
        return p
    }
}

// The formatted form of one reply's text. While it streams, formatting runs as often as there's
// time for, always ending with the newest text.
@MainActor @Observable final class BodyModel {
    private(set) var blocks: [MdBlock]?
    private(set) var tick = 0 // goes up when formulas were drawn
    @ObservationIgnored private var want: (text: String, live: Bool)?
    @ObservationIgnored private var shown: String?
    @ObservationIgnored private var at = Place() // the session and steps its links are for
    @ObservationIgnored private var busy = false
    @ObservationIgnored private let ours: Bool // from the open session, whose folder's paths are shortened
    init(ours: Bool = true) { self.ours = ours }

    // ended: it was live until now. Files that steps named meanwhile become links in it.
    func show(_ text: String, live: Bool, ended: Bool = false) {
        let now = ours ? Paths.place : Place()
        guard text != shown || want != nil || (ended ? now != at : now.folder != at.folder) else { return }
        want = (text, live)
        guard !busy else { return }
        busy = true
        Task {
            while let w = want {
                want = nil
                let started = ContinuousClock.now
                await format(w.text, live: w.live)
                if w.live {
                    // Under half of the time goes to formatting, and at most ~40 updates a second.
                    let took = ContinuousClock.now - started
                    try? await Task.sleep(for: max(.milliseconds(25), took))
                }
            }
            busy = false
        }
    }
    // For a chat being opened: formatted before it's on screen, so nothing jumps.
    // That chat isn't the store's yet, so what its links are for is given.
    func ready(_ text: String, in place: Place, until: ContinuousClock.Instant) async {
        guard shown != text || at != place, !busy else { return }
        await format(text, live: false, in: place, until: until)
    }
    // How long text waits for its formulas, so they are there from the start and nothing moves. The
    // hidden page that draws them can be slow to start; then they come in once they are drawn.
    nonisolated static var patience: ContinuousClock.Instant { ContinuousClock.now.advanced(by: .milliseconds(700)) }
    private func format(_ text: String, live: Bool, in given: Place? = nil, until: ContinuousClock.Instant = BodyModel.patience) async {
        let place = given ?? (ours ? Paths.place : Place())
        let d = await Formatter.shared.doc(text, in: place, keep: !live)
        let missing = Array(Set(d.flatMap(\.formulas))).filter { MathStore.shared.drawn[$0] == nil }
        if !missing.isEmpty {
            Task { await draw(missing) }
            while !live, !Task.isCancelled, ContinuousClock.now < until, missing.contains(where: { MathStore.shared.drawn[$0] == nil }) { try? await Task.sleep(for: .milliseconds(15)) }
        }
        shown = text; at = place
        if blocks != d { blocks = d }
    }
    // Formulas the hidden page didn't get ready in time are asked for again, a little later each time.
    private func draw(_ list: [Formula], wait: Double = 0) async {
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        _ = await MathStore.shared.draw(list)
        tick += 1
        let left = list.filter { MathStore.shared.drawn[$0] == nil }
        if !left.isEmpty, wait < 5 { await draw(left, wait: max(0.4, wait * 2)) }
    }
}
