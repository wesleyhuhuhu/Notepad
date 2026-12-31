import SwiftUI

struct ChipMark: TextAttribute {}
struct SlantMark: TextAttribute {} // Geist has no italic, so it's slanted while drawing, as browsers do

// When each part of a growing text arrived, counted in glyphs.
struct Arrival: Equatable { let from: Int; let at: TimeInterval }

// Draws part of a laid out paragraph, counted in glyphs: the chips behind inline code that start in
// it, and its text.
enum Ink {
    static let time = 0.55 // how long a word takes to arrive

    static func draw(_ layout: Text.Layout, _ part: Range<Int>, in ctx: GraphicsContext) {
        var pos = 0
        for line in layout {
            let start = pos
            pos += line.reduce(0) { $0 + $1.count }
            guard start < part.upperBound, pos > part.lowerBound else { continue }
            var box: CGRect?, first = start, at = start, plain = true // a chip's padding and text are separate runs
            for run in line {
                if run[ChipMark.self] != nil {
                    if box == nil { first = at }
                    box = box?.union(run.typographicBounds.rect) ?? run.typographicBounds.rect
                } else if let b = box { if part.contains(first) { chip(b, in: ctx) }; box = nil }
                if run[SlantMark.self] != nil { plain = false }
                at += run.count
            }
            if let box, part.contains(first) { chip(box, in: ctx) }
            if plain, part.lowerBound <= start, pos <= part.upperBound { ctx.draw(line); continue }
            at = start
            for run in line {
                let end = at + run.count
                defer { at = end }
                guard end > part.lowerBound, at < part.upperBound else { continue }
                let c = slanted(run, ctx)
                if part.lowerBound <= at, end <= part.upperBound { c.draw(run); continue }
                for (i, glyph) in run.enumerated() where part.contains(at + i) { c.draw(glyph) }
            }
        }
    }
    private static func slanted(_ run: Text.Layout.Run, _ ctx: GraphicsContext) -> GraphicsContext {
        guard run[SlantMark.self] != nil else { return ctx }
        var c = ctx
        c.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.2, d: 1, tx: 0.2 * run.typographicBounds.origin.y, ty: 0))
        return c
    }
    private static func chip(_ r: CGRect, in ctx: GraphicsContext) {
        let box = Path(roundedRect: r.insetBy(dx: -1, dy: -0.5), cornerRadius: 5.5, style: .continuous)
        ctx.fill(box, with: .color(C.codeBg))
        ctx.stroke(box, with: .color(C.border), lineWidth: 1)
    }
}

// Draws a paragraph. While it's being written, new words come up in the accent colour and settle
// into the text.
struct InkRenderer: TextRenderer {
    var arrivals: [Arrival] = []
    var now: TimeInterval = 0

    // Hardly any at the sides: iOS makes lines that much longer.
    var displayPadding: EdgeInsets { EdgeInsets(top: 4, leading: 2, bottom: 6, trailing: 3) }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let coming = arrivals.filter { now - $0.at < Ink.time }
        Ink.draw(layout, 0..<(coming.first?.from ?? .max), in: ctx)
        for (i, a) in coming.enumerated() {
            let part = a.from..<(i + 1 < coming.count ? max(a.from, coming[i + 1].from) : Int.max)
            let e = 1 - pow(1 - max(0, min(1, (now - a.at) / Ink.time)), 3)
            var c = ctx
            c.opacity = min(1, e * 1.25)
            c.translateBy(x: 0, y: (1 - e) * 5)
            c.drawLayer { l in
                Ink.draw(layout, part, in: l)
                l.blendMode = .sourceAtop
                l.fill(Path(area(layout, from: a.from)), with: .color(C.accent.opacity(1 - e)))
            }
        }
    }
    private func area(_ layout: Text.Layout, from: Int) -> CGRect {
        var r = CGRect.null, pos = 0
        for line in layout {
            pos += line.reduce(0) { $0 + $1.count }
            if pos > from { r = r.union(line.typographicBounds.rect) }
        }
        return r.isNull ? .zero : r.insetBy(dx: -8, dy: -6)
    }
}

struct RichText: View {
    let pieces: [Piece]
    var size: CGFloat = 15.5
    var weight: CGFloat = 400
    var color: Color = C.text
    var spacing: CGFloat = 5.5
    var live = false // still being written
    var caret = false
    var tick = 0
    @State private var ledger = Ledger()
    @State private var settled: TimeInterval? // the arrival after which everything had settled
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let text = text, arrivals = ledger.arrivals(length, live: live)
        Group {
            if live || caret {
                let still = settled == arrivals.last?.at
                TimelineView(.animation(paused: Move.calm || still)) { t in
                    text.textRenderer(InkRenderer(arrivals: arrivals, now: still || Move.calm ? .greatestFiniteMagnitude : t.date.timeIntervalSinceReferenceDate))
                }
                .overlayPreferenceValue(Text.LayoutKey.self) { l in
                    if caret, let l = l.first, let line = l.layout.last {
                        GeometryReader { g in
                            let b = line.typographicBounds, h = b.ascent + b.descent, o = g[l.origin], x = o.x + b.rect.maxX + 4
                            Caret(height: h * 0.84).offset(x: x, y: o.y + b.rect.minY + h * 0.08)
                                .animation(Move.calm ? nil : .smooth(duration: 0.14), value: x)
                                .id(l.layout.count) // on a new line it starts there, instead of gliding over
                        }
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .transition(.identity) // the finished text takes its place at once
            } else if marked { text.textRenderer(InkRenderer()).transition(.identity) } else { text.transition(.identity) }
        }
        .lineSpacing(spacing)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: arrivals.last?.at) {
            guard let at = arrivals.last?.at else { return }
            try? await Task.sleep(for: .seconds(Ink.time + 0.05))
            if !Task.isCancelled { settled = at }
        }
    }

    // Remembers when each part of the text came in.
    @MainActor private final class Ledger {
        private var list: [Arrival] = [], known: Int?
        func arrivals(_ n: Int, live: Bool) -> [Arrival] {
            guard n != known else { return list }
            defer { known = n }
            guard live, !Move.calm else { list = []; return list }
            let from = known ?? (n < 400 ? 0 : n), now = Date().timeIntervalSinceReferenceDate
            list = list.filter { now - $0.at < Ink.time && $0.from < n }
            if n > from { list.append(Arrival(from: from, at: now)) }
            return list
        }
    }

    private var marked: Bool { pieces.contains { if case .text(_, let f, _) = $0 { return f.contains(.code) || f.contains(.kbd) || f.contains(.italic) } else { return false } } }
    private var length: Int { pieces.reduce(0) { n, p in if case .text(let s, let f, _) = p { return n + s.count + (f.contains(.code) || f.contains(.kbd) ? 2 : 0) } else { return n + 1 } } } // a chip's padding is two more

    private var text: Text {
        var out = Text(verbatim: "")
        for p in pieces {
            switch p {
            case .text(let s, let f, let link): out = out + run(s, f, link)
            case .math(let tex, let display, let raw):
                let f = Formula(tex: tex, display: display)
                if let d = MathStore.shared.inline(f, UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))) {
                    out = out + Text(Image(uiImage: d.image)).baselineOffset(-d.depth)
                } else { out = out + Text(verbatim: raw).font(.g(size, weight)) }
            case .image(let url, let alt, _):
                if let img = Pictures.shared.ready[Pictures.key(url)] { out = out + Text(Image(uiImage: img)) } else { out = out + Text(verbatim: alt.isEmpty ? "[image]" : "[\(alt)]").font(.g(size, weight)).foregroundColor(C.muted) }
            }
        }
        return out.font(.g(size, weight)).foregroundColor(color)
    }
    private func run(_ s: String, _ f: Style, _ link: String?) -> Text {
        let bold = f.contains(.bold)
        let small = f.contains(.sub) || f.contains(.sup)
        let sz = small ? size * 0.76 : size
        if f.contains(.code) || f.contains(.kbd) {
            // A small space on both sides is the chip's padding; it never ends up on another line.
            var a = AttributedString(s), pad = AttributedString("\u{a0}")
            a.font = .m(sz * 0.88, bold ? 600 : 400)
            pad.font = .m(sz * 0.42)
            if let link, let u = URL(string: link) { a.link = u; a.foregroundColor = C.accent }
            return Text(pad + a + pad).customAttribute(ChipMark())
        }
        var a = AttributedString(s)
        a.font = .g(sz, bold ? max(650, weight) : weight)
        if f.contains(.strike) { a.strikethroughStyle = .single }
        if f.contains(.under) { a.underlineStyle = .single }
        if f.contains(.mark) { a.backgroundColor = C.warn.opacity(0.3) }
        if f.contains(.sup) { a.baselineOffset = size * 0.34 }
        if f.contains(.sub) { a.baselineOffset = -size * 0.16 }
        if let link, let u = URL(string: link) { a.link = u; a.foregroundColor = C.accent; a.underlineStyle = .single }
        return f.contains(.italic) ? Text(a).customAttribute(SlantMark()) : Text(a)
    }
}

// Pictures inside replies.
@MainActor @Observable final class Pictures {
    static let shared = Pictures()
    private(set) var ready: [String: UIImage] = [:]
    private(set) var failed: Set<String> = []
    @ObservationIgnored private(set) var files: [String: Data] = [:] // as they came, to save or share
    @ObservationIgnored private(set) var names: [String: String] = [:] // of files on the PC
    private(set) var why: [String: String] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    // A file on the PC is another one in each conversation: pcfile:<conversation>|<path>
    static func key(_ url: String) -> String { url.hasPrefix(PCFile.scheme) ? "\(PCFile.scheme)\(Store.shared.chat?.id ?? "")|\(url.dropFirst(PCFile.scheme.count))" : url }
    // Goes on when the view that asked is gone: a reply's text is laid out anew while it grows and when
    // it ends, and a picture that's made when it's asked for takes seconds.
    func load(_ url: String) {
        guard ready[url] == nil, !failed.contains(url), loading.insert(url).inserted else { return }
        if url.hasPrefix(PCFile.scheme) { Task { await loadFile(url) }; return }
        Task {
            if let (d, i) = await Self.fetch(url) { files[url] = d; withAnimation(Move.fade) { ready[url] = i } } else { failed.insert(url) }
            loading.remove(url)
        }
    }
    func again(_ url: String) { failed.remove(url); load(url) }
    private func loadFile(_ key: String) async {
        defer { loading.remove(key) }
        let parts = key.dropFirst(PCFile.scheme.count).split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let path = parts[1].removingPercentEncoding else { failed.insert(key); return }
        // Only the open conversation's stay.
        for k in ready.keys where k.hasPrefix(PCFile.scheme) && !k.hasPrefix("\(PCFile.scheme)\(parts[0])|") { ready[k] = nil; files[k] = nil }
        do {
            let f = try await PCFile.get(path, chat: parts[0], quiet: true)
            if files[key] == f.data, ready[key] != nil { return }
            guard let i = await f.picture else { throw ApiError(message: "It isn't a picture that can be shown.") }
            files[key] = f.data; names[key] = f.name; failed.remove(key)
            withAnimation(Move.fade) { ready[key] = i }
        } catch {
            guard ready[key] == nil else { return }
            why[key] = Api.friendly(error).message
            failed.insert(key)
        }
    }
    // After a reply: it can have made or changed the files its pictures come from.
    func refresh(_ chat: String) {
        let mine = "\(PCFile.scheme)\(chat)|"
        for k in Set(ready.keys).union(failed) where k.hasPrefix(mine) && loading.insert(k).inserted { Task { await loadFile(k) } }
    }

    private nonisolated static func fetch(_ url: String) async -> (Data?, UIImage)? {
        if url.hasPrefix("data:") { return UIImage.fromDataURL(url).map { (nil, $0) } }
        guard let u = URL(string: url) else { return nil }
        for wait in [3, 8, 0] {
            if let (d, r) = try? await URLSession.shared.data(for: URLRequest(url: u, timeoutInterval: 120)) {
                let code = (r as? HTTPURLResponse)?.statusCode ?? 200
                if code < 300, let i = UIImage(data: d) { return (d, await i.byPreparingForDisplay() ?? i) }
                if code < 500, ![408, 425, 429].contains(code) { return nil } // it won't be there the next time either
            }
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        }
        return nil
    }
}
