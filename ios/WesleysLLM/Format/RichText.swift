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

struct InkRenderer: TextRenderer {
    var until = Int.max // the glyphs from here on are still arriving, and drawn by Arriving
    var displayPadding: EdgeInsets { EdgeInsets(top: 4, leading: 6, bottom: 6, trailing: 14) }
    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) { Ink.draw(layout, 0..<until, in: ctx) }
}

// The end of a paragraph that's being written: new words come up in the accent colour and settle
// into the text, with the caret after them. Only this small part is drawn again on every frame.
struct Arriving: View {
    let layout: Text.Layout
    let origin: CGPoint
    let arrivals: [Arrival]
    let caret: Bool
    let still: Bool // everything has settled

    var body: some View {
        let area = area
        if !area.isNull {
            TimelineView(.animation(paused: Move.calm || (still && !caret))) { t in
                let now = still && !caret ? .infinity : t.date.timeIntervalSinceReferenceDate
                Canvas { ctx, _ in
                    ctx.translateBy(x: -area.minX, y: -area.minY)
                    for (i, a) in arrivals.enumerated() {
                        let part = a.from..<(i + 1 < arrivals.count ? max(a.from, arrivals[i + 1].from) : Int.max)
                        let p = Move.calm ? 1 : max(0, min(1, (now - a.at) / Ink.time))
                        if p >= 1 { Ink.draw(layout, part, in: ctx); continue }
                        let e = 1 - pow(1 - p, 3)
                        var c = ctx
                        c.opacity = min(1, e * 1.25)
                        c.translateBy(x: 0, y: (1 - e) * 5)
                        c.drawLayer { l in
                            Ink.draw(layout, part, in: l)
                            l.blendMode = .sourceAtop
                            l.fill(Path(area), with: .color(C.accent.opacity(1 - e)))
                        }
                    }
                    if caret { drawCaret(ctx, now) }
                }
            }
            .frame(width: area.width, height: area.height)
            .offset(x: origin.x + area.minX, y: origin.y + area.minY)
        }
    }
    // The lines with arriving words, and the last one for the caret.
    private var area: CGRect {
        let from = arrivals.first?.from ?? .max
        var r = CGRect.null, pos = 0
        for line in layout {
            pos += line.reduce(0) { $0 + $1.count }
            if pos > from { r = r.union(line.typographicBounds.rect) }
        }
        if caret, let l = layout.last { r = r.union(l.typographicBounds.rect) }
        return r.isNull ? r : CGRect(x: r.minX - 8, y: r.minY - 6, width: r.width + 28, height: r.height + 16)
    }
    private func drawCaret(_ ctx: GraphicsContext, _ now: TimeInterval) {
        guard let line = layout.last else { return }
        let b = line.typographicBounds, h = b.ascent + b.descent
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
    @State private var ledger = Ledger()
    @State private var settled: TimeInterval? // the arrival after which everything had settled
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let text = text, arrivals = ledger.arrivals(length, live: live)
        Group {
            if live || caret {
                text.textRenderer(InkRenderer(until: arrivals.first?.from ?? .max))
                    .overlayPreferenceValue(Text.LayoutKey.self) { l in
                        if let l = l.first, caret || !arrivals.isEmpty {
                            GeometryReader { g in Arriving(layout: l.layout, origin: g[l.origin], arrivals: arrivals, caret: caret, still: settled == arrivals.last?.at) }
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
