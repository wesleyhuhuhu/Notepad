import SwiftUI

struct ChipMark: TextAttribute {}
struct SlantMark: TextAttribute {} // Geist has no italic, so it's slanted while drawing, as browsers do

// When each part of a growing text arrived, counted in glyphs.
struct Arrival: Equatable { let from: Int; let at: TimeInterval }

// Draws a paragraph: a chip behind inline code, and new words that arrive in the accent colour and
// settle into the text. The caret follows the last word while a reply is being written.
struct InkRenderer: TextRenderer {
    var arrivals: [Arrival] = []
    var now: TimeInterval = 0
    var caret = false
    static let time = 0.55

    var displayPadding: EdgeInsets { EdgeInsets(top: 4, leading: 6, bottom: 6, trailing: 14) }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        for line in layout {
            var box: CGRect? // a chip's padding and text are separate runs
            for run in line {
                if run[ChipMark.self] != nil { box = box?.union(run.typographicBounds.rect) ?? run.typographicBounds.rect } else if let b = box { chip(b, in: ctx); box = nil }
            }
            if let box { chip(box, in: ctx) }
        }
        guard let first = arrivals.first?.from else {
            for line in layout { whole(line, in: ctx) }
            if caret { drawCaret(layout, in: ctx) }
            return
        }
        var pos = 0
        for line in layout {
            let count = line.reduce(0) { $0 + $1.count }
            if pos + count <= first { whole(line, in: ctx); pos += count; continue }
            for run in line {
                let ctx = slanted(run, ctx)
                if pos + run.count <= first { ctx.draw(run); pos += run.count; continue }
                for glyph in run {
                    let p = progress(pos)
                    pos += 1
                    if p >= 1 { ctx.draw(glyph); continue }
                    let e = 1 - pow(1 - p, 3)
                    var g = ctx
                    g.opacity = min(1, e * 1.25)
                    g.translateBy(x: 0, y: (1 - e) * 5)
                    if p < 0.7 {
                        // Tinted on the way in.
                        var tint = g
                        tint.addFilter(.colorMultiply(C.accent.opacity(1)))
                        tint.addFilter(.brightness(0.15 * (1 - e)))
                        tint.draw(glyph)
                        g.opacity = e * e
                    }
                    g.draw(glyph)
                }
            }
        }
        if caret { drawCaret(layout, in: ctx) }
    }
    private func whole(_ line: Text.Layout.Line, in ctx: GraphicsContext) {
        if line.contains(where: { $0[SlantMark.self] != nil }) { for run in line { slanted(run, ctx).draw(run) } } else { ctx.draw(line) }
    }
    private func slanted(_ run: Text.Layout.Run, _ ctx: GraphicsContext) -> GraphicsContext {
        guard run[SlantMark.self] != nil else { return ctx }
        var c = ctx
        c.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.2, d: 1, tx: 0.2 * run.typographicBounds.origin.y, ty: 0))
        return c
    }
    private func progress(_ i: Int) -> Double {
        var at: TimeInterval?
        for a in arrivals where a.from <= i { at = a.at }
        guard let at else { return 1 }
        return max(0, min(1, (now - at) / Self.time))
    }
    private func chip(_ r: CGRect, in ctx: GraphicsContext) {
        let box = Path(roundedRect: r.insetBy(dx: -1, dy: -0.5), cornerRadius: 5.5, style: .continuous)
        ctx.fill(box, with: .color(C.codeBg))
        ctx.stroke(box, with: .color(C.border), lineWidth: 1)
    }
    private func drawCaret(_ layout: Text.Layout, in ctx: GraphicsContext) {
        guard let line = layout.last else { return }
        let b = line.typographicBounds
        let h = b.ascent + b.descent
        let r = CGRect(x: b.rect.maxX + 4, y: b.rect.minY + h * 0.08, width: 6.5, height: h * 0.84)
        var c = ctx
        c.opacity = 0.65 + 0.35 * cos(now * 5.6)
        c.fill(Path(roundedRect: r, cornerRadius: 3.2, style: .continuous), with: .linearGradient(Gradient(colors: [C.accent3, C.accent, C.accent2]), startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY)))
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
    @State private var arrivals: [Arrival] = []
    @State private var known: Int?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let count = length, text = text
        Group {
            if live || caret {
                TimelineView(.animation(paused: Move.calm)) { t in
                    let now = t.date.timeIntervalSinceReferenceDate
                    text.textRenderer(InkRenderer(arrivals: arrivals.filter { now - $0.at < InkRenderer.time }, now: now, caret: caret))
                }
                .transition(.identity) // the finished text takes its place at once
            } else if marked { text.textRenderer(InkRenderer()).transition(.identity) } else { text.transition(.identity) }
        }
        .lineSpacing(spacing)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: count, initial: true) { _, n in arrived(n) }
    }

    private func arrived(_ n: Int) {
        defer { known = n }
        guard live, !Move.calm else { return }
        let from = known ?? (n < 400 ? 0 : n)
        guard n > from else { return }
        let now = Date().timeIntervalSinceReferenceDate
        arrivals = arrivals.filter { now - $0.at < InkRenderer.time && $0.from < n } + [Arrival(from: from, at: now)]
    }

    private var marked: Bool { pieces.contains { if case .text(_, let f, _) = $0 { return f.contains(.code) || f.contains(.kbd) || f.contains(.italic) } else { return false } } }
    private var length: Int { pieces.reduce(0) { n, p in if case .text(let s, _, _) = p { return n + s.count } else { return n + 1 } } }

    private var text: Text {
        var out = Text(verbatim: "")
        for p in pieces {
            switch p {
            case .text(let s, let f, let link): out = out + run(s, f, link)
            case .math(let tex, let display, let raw):
                let f = Formula(tex: tex, display: display)
                if let d = MathStore.shared.drawn[f], let img = d.image {
                    let ink = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
                    out = out + Text(Image(uiImage: d.colored ? img : img.withTintColor(ink, renderingMode: .alwaysOriginal))).baselineOffset(-d.depth)
                } else { out = out + Text(verbatim: raw).font(.g(size, weight)) }
            case .image(let url, let alt):
                if let img = Pictures.shared.ready[url] { out = out + Text(Image(uiImage: img)) } else { out = out + Text(verbatim: alt.isEmpty ? "[image]" : "[\(alt)]").font(.g(size, weight)).foregroundColor(C.muted) }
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
    @ObservationIgnored private var asked: Set<String> = []
    func load(_ url: String) async {
        guard !asked.contains(url) else { return }
        asked.insert(url)
        if let i = UIImage.fromDataURL(url) { ready[url] = i; return }
        guard let u = URL(string: url), let (d, _) = try? await URLSession.shared.data(from: u), let i = UIImage(data: d) else { return }
        ready[url] = i
    }
}
