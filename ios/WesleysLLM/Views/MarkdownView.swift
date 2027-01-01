import SwiftUI

// A reply's text, formatted.
struct MarkdownBody: View {
    let model: BodyModel
    let text: String
    var live = false
    var size: CGFloat = 15.5
    var color: Color = C.text

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let blocks = model.blocks {
                BlockList(blocks: blocks, live: live, size: size, color: color, tick: model.tick)
            } else if !text.isEmpty {
                Text(verbatim: text).font(.g(size)).foregroundStyle(color).lineSpacing(5.5)
            }
            if live, text.isEmpty { Caret() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: text, initial: true) { _, t in model.show(t, live: live) }
        .onChange(of: live) { _, l in if !l { model.show(text, live: false, ended: true) } }
    }
}

struct Caret: View {
    var height: CGFloat = 17
    @State private var dim = false
    var body: some View {
        RoundedRectangle(cornerRadius: 3).fill(LinearGradient(colors: [C.accent3, C.accent, C.accent2], startPoint: .top, endPoint: .bottom))
            .frame(width: 7, height: height).opacity(dim ? 0.35 : 1)
            .onAppear { if !Move.calm { withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { dim = true } } }
    }
}

struct BlockList: View {
    let blocks: [MdBlock]
    var live = false
    var end: Bool? = nil // whether the text ends here, for the caret
    var size: CGFloat
    var color: Color
    var tick: Int
    var tight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { i, b in
                BlockView(block: b, live: live && i >= blocks.count - 2, last: (end ?? live) && i == blocks.count - 1, size: size, color: color, tick: tick)
                    .equatable()
                    .padding(.top, i == 0 ? 0 : gap(blocks[i - 1], b))
            }
        }
    }
    private func gap(_ a: MdBlock, _ b: MdBlock) -> CGFloat {
        if case .heading = b { return size * 1.4 }
        if case .heading = a { return size * 0.5 }
        if case .rule = a { return size * 1.6 }
        if case .rule = b { return size * 1.6 }
        if case .code = a { return size * 0.95 }
        if case .code = b { return size * 0.95 }
        return tight ? size * 0.3 : size * 0.75
    }
}

struct BlockView: View, Equatable {
    let block: MdBlock
    let live: Bool
    let last: Bool
    let size: CGFloat
    let color: Color
    let tick: Int

    nonisolated static func == (a: BlockView, b: BlockView) -> Bool {
        a.live == b.live && a.last == b.last && a.size == b.size && a.tick == b.tick && a.color == b.color && a.block == b.block
    }

    var body: some View {
        switch block {
        case .para(let p):
            VStack(alignment: .leading, spacing: 8) {
                let parts = split(p)
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    switch part {
                    case .words(let w): RichText(pieces: w, size: size, color: color, live: live, caret: last && i == parts.count - 1, tick: tick)
                    case .math(let m, let raw): MathBlock(tex: m, raw: raw, size: size, color: color, tick: tick)
                    case .picture(let u, let alt, let link): PictureView(url: u, alt: alt, link: link)
                    }
                }
            }
        case .heading(let d, let p):
            RichText(pieces: p, size: size * (d == 1 ? 1.45 : d == 2 ? 1.25 : d == 3 ? 1.08 : 1), weight: 650, color: color, spacing: 2, live: live, caret: last, tick: tick)
                .accessibilityAddTraits(.isHeader)
        case .code(let s, let lang, let file): CodeBlock(code: s, lang: lang, file: file, live: last)
        case .math(let m, let raw): MathBlock(tex: m, raw: raw, size: size, color: color, tick: tick)
        case .rule: Rectangle().fill(C.border).frame(height: 1)
        case .quote(let b):
            BlockList(blocks: b, live: live, end: last, size: size, color: C.muted, tick: tick)
                .padding(.leading, 16).padding(.vertical, 2)
                .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 1.5).fill(C.accentLine).frame(width: 3) }
        case .list(let ordered, let start, let loose, let items):
            VStack(alignment: .leading, spacing: loose ? size * 0.6 : size * 0.28) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        marker(item, ordered: ordered, n: start + i)
                            .frame(minWidth: ordered ? CGFloat(String(start + items.count - 1).count) * size * 0.58 + 5 : 12, alignment: .trailing)
                        BlockList(blocks: item.blocks, live: live && i == items.count - 1, end: last && i == items.count - 1, size: size, color: color, tick: tick, tight: !loose)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.leading, 4)
        case .table(let align, let head, let rows): TableView(align: align, head: head, rows: rows, size: size, color: color, tick: tick)
        }
    }

    @ViewBuilder private func marker(_ item: MdBlock.Item, ordered: Bool, n: Int) -> some View {
        if item.check > 0 {
            Image(systemName: item.check == 2 ? "checkmark.square.fill" : "square").font(.system(size: size * 0.9)).foregroundStyle(item.check == 2 ? C.accent : C.faint)
        } else if ordered { Text(verbatim: "\(n).").font(.g(size)).monospacedDigit().foregroundStyle(C.faint) } else { Text(verbatim: "•").font(.g(size)).foregroundStyle(C.faint) }
    }

    private enum Part { case words([Piece]), math(String, String), picture(String, String, String?) }
    // Formulas and pictures on their own line stand between the paragraph's text.
    private func split(_ p: [Piece]) -> [Part] {
        var out: [Part] = [], words: [Piece] = []
        func flush() {
            let blank = words.allSatisfy { if case .text(let s, _, _) = $0 { return s.trimmed.isEmpty } else { return false } }
            if !blank { out.append(.words(words)) }
            words = []
        }
        for x in p {
            switch x {
            case .math(let m, true, let raw): flush(); out.append(.math(m, raw))
            case .image(let u, let alt, let link): flush(); out.append(.picture(u, alt, link))
            default: words.append(x)
            }
        }
        flush()
        return out
    }
}

struct PictureView: View {
    let url: String, alt: String
    var link: String? // what the reply linked the picture to
    private var key: String { Pictures.key(url) }
    private var name: String { alt.isEmpty ? "Picture" : alt }
    var body: some View {
        Group {
            if let i = Pictures.shared.ready[key] {
                Button { Haptic.tap(); PictureScreen.show(i, file: Pictures.shared.files[key], name: name, link: link == url || link?.hasPrefix(PCFile.scheme) == true ? nil : link, fileName: Pictures.shared.names[key]) } label: {
                    Image(uiImage: i).resizable().scaledToFit().frame(maxWidth: min(i.size.width, 700)).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(Press(scale: 0.98))
                .transition(.opacity).accessibilityLabel(name).accessibilityHint("Opens it large").accessibilityIdentifier("picture")
            } else if Pictures.shared.failed.contains(key) {
                Button { Haptic.tap(); Pictures.shared.again(key) } label: {
                    card { Image(systemName: "arrow.clockwise").font(.system(size: 15, weight: .semibold)); Text(verbatim: "\(name) didn't load. \(Pictures.shared.why[key].map { $0 + " " } ?? "")Tap to try again.") }
                }
                .buttonStyle(Press(scale: 0.98)).accessibilityIdentifier("pictureFailed")
            } else { card { Spinner(size: 18); Text(verbatim: name) }.accessibilityElement(children: .combine).accessibilityIdentifier("pictureLoading") }
        }
        .onChange(of: key, initial: true) { _, k in Pictures.shared.load(k) }
    }
    private func card(@ViewBuilder _ what: () -> some View) -> some View {
        VStack(spacing: 10) { what() }
            .font(.g(13)).foregroundStyle(C.muted).multilineTextAlignment(.center).lineLimit(6).padding(16)
            .frame(maxWidth: 420, minHeight: 170)
            .background(C.chip, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(C.border))
            .contentShape(Rectangle())
    }
}

// A formula on its own line. One wider than the screen scrolls by itself.
struct MathBlock: View {
    let tex: String, raw: String
    let size: CGFloat
    let color: Color
    let tick: Int
    var body: some View {
        if let d = MathStore.shared.drawn[Formula(tex: tex, display: true)], let i = d.image {
            ViewThatFits(in: .horizontal) {
                Image(uiImage: i).frame(maxWidth: .infinity)
                ScrollView(.horizontal) { Image(uiImage: i).padding(.bottom, 4) }.scrollIndicators(.hidden)
            }
            .foregroundStyle(color)
            .padding(.vertical, 4)
            .accessibilityLabel(tex)
        } else { Text(verbatim: raw).font(.m(size * 0.88)).foregroundStyle(C.muted) }
    }
}

// Gives its content the width it wants, up to a limit, so long cells wrap.
struct CapWidth: Layout {
    var cap: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let v = subviews.first else { return .zero }
        let w = min(v.sizeThatFits(.unspecified).width, cap)
        let s = v.sizeThatFits(ProposedViewSize(width: ceil(w), height: nil))
        return CGSize(width: ceil(min(max(w, s.width), cap)), height: s.height)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: b.origin, proposal: ProposedViewSize(width: b.width, height: b.height))
    }
}

struct TableView: View {
    let align: [String], head: [[Piece]], rows: [[[Piece]]]
    let size: CGFloat
    let color: Color
    let tick: Int
    private func side(_ c: Int) -> Alignment { c < align.count ? (align[c] == "center" ? .center : align[c] == "right" ? .trailing : .leading) : .leading }

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(head.enumerated()), id: \.offset) { c, h in
                        cell(h, c, weight: 600, color: C.muted, size: size * 0.87)
                    }
                }
                .background(C.chip)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    Rectangle().fill(C.border).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    GridRow { ForEach(Array(r.enumerated()), id: \.offset) { c, x in cell(x, c, weight: 400, color: color, size: size * 0.92) } }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(C.border))
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }
    private func cell(_ p: [Piece], _ c: Int, weight: CGFloat, color: Color, size: CGFloat) -> some View {
        CapWidth(cap: 250) { RichText(pieces: p, size: size, weight: weight, color: color, spacing: 3, tick: tick) }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: side(c))
    }
}

// Which code blocks have their header at the top of the conversation right now, because you're in the
// middle of them: nothing fades out up there then, and "Start of reply" makes room.
@MainActor @Observable final class Pins {
    private(set) var any = false
    @ObservationIgnored private var ids: Set<UUID> = []
    func set(_ id: UUID, _ on: Bool) {
        if on { ids.insert(id) } else { ids.remove(id) }
        if any == ids.isEmpty { any = !ids.isEmpty }
    }
}

struct CodeBlock: View {
    let code: String
    let lang: String
    let file: String
    let live: Bool
    nonisolated static let head: CGFloat = 33 // the header's height, with the line under it
    @Environment(Pins.self) private var pins: Pins?
    @State private var id = UUID()
    @State private var pinned = false // the header is at the top of the screen, not of the block
    @State private var paint: [Paint]?
    @State private var painted = "" // the code `paint` is for
    @State private var next = ContinuousClock.now
    @State private var copied = false
    #if DEBUG
    private static let shown = ProcessInfo.processInfo.environment["TEST_BRIDGE"] == nil ? 1.6 : 12 // the test Macs are slow to look
    #else
    private static let shown = 1.6
    #endif

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: Self.head) // the header is over it
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, c in c.text.textRenderer(InkRenderer()).lineSpacing(4).fixedSize() }
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .background(C.preBg)
        .overlay {
            // As tall as the block, so the header can move down in it: it stays at the top of the screen while
            // the block goes past, and leaves with its end. Only what's drawn moves; nothing is laid out again.
            VStack(spacing: 0) { header; Spacer(minLength: 0) }
                .visualEffect { v, g in
                    v.offset(y: min(max(0, -g.frame(in: .scrollView(axis: .vertical)).minY), max(0, g.size.height - Self.head)))
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(C.border))
        .onGeometryChange(for: Bool.self) { g in
            let f = g.frame(in: .scrollView(axis: .vertical))
            return f.minY < -0.5 && f.maxY > 8
        } action: { on in pinned = on; pins?.set(id, on) }
        .onDisappear { pins?.set(id, false) }
        .task(id: Key(code: code, live: live)) { await color() }
    }

    // The language, the file if the reply names one, and Copy.
    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if !lang.isEmpty { Text(verbatim: lang).font(.m(12)).foregroundStyle(C.preText.opacity(0.6)).lineLimit(1).fixedSize() }
                if !file.isEmpty {
                    if !lang.isEmpty { Rectangle().fill(C.preText.opacity(0.18)).frame(width: 1, height: 15) }
                    let cut = file.lastIndex { $0 == "/" || $0 == "\\" }.map { file.index(after: $0) } ?? file.startIndex
                    HStack(spacing: 0) { // when there's little room the folders give way first
                        if cut > file.startIndex { Text(verbatim: String(file[..<cut])).foregroundStyle(C.preText.opacity(0.6)).truncationMode(.tail) }
                        Text(verbatim: String(file[cut...])).foregroundStyle(C.preText).truncationMode(.middle).layoutPriority(1)
                    }
                    .font(.m(12.5, 500)).lineLimit(1)
                    .accessibilityElement(children: .ignore).accessibilityLabel(file).accessibilityIdentifier("codeFile")
                }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = code
                    Haptic.good()
                    withAnimation(Move.pop) { copied = true }
                    Task { try? await Task.sleep(for: .seconds(Self.shown)); withAnimation(Move.fade) { copied = false } }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "square.on.square").contentTransition(.symbolEffect(.replace)).frame(width: 14)
                        Text(copied ? "Copied" : "Copy").contentTransition(.numericText())
                    }
                    .font(.g(12, 500)).foregroundStyle(copied ? C.accent2 : C.preText.opacity(0.65))
                    .padding(.horizontal, 10).frame(minHeight: 32).contentShape(Rectangle())
                }
                .buttonStyle(Press()).fixedSize()
                .accessibilityLabel(copied ? "Copied" : "Copy code").accessibilityIdentifier("copyCode")
            }
            .padding(.leading, 14).padding(.trailing, 4).frame(height: Self.head - 1)
            Rectangle().fill(C.preText.opacity(0.12)).frame(height: 1)
        }
        .background { C.preBg.padding(.top, -20) } // also above it: the last bit of a scroll can leave a gap there, and the code would show
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [.black.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom).frame(height: 9).offset(y: 9)
                .opacity(pinned ? 1 : 0).animation(Move.fade, value: pinned).allowsHitTesting(false)
        }
    }
    private struct Key: Equatable { let code: String, live: Bool }

    // While it grows, colouring runs only as often as its length allows; the newest lines are plain meanwhile.
    private func color() async {
        guard !lang.isEmpty, painted != code || paint == nil else { return }
        if live, ContinuousClock.now < next { return }
        let start = ContinuousClock.now
        guard let p = await Formatter.shared.paint(code, lang: lang, keep: !live), !Task.isCancelled || live else { return }
        paint = p; painted = code
        let now = ContinuousClock.now
        next = now + (now - start) * 8
    }

    // Pieces of about 60 lines, so a long block doesn't lay out as one huge text.
    private struct Chunk {
        var parts: [(AttributedString, slant: Bool)] = []
        mutating func add(_ a: AttributedString, _ slant: Bool) { if parts.last?.slant == slant { parts[parts.count - 1].0 += a } else { parts.append((a, slant)) } }
        var text: Text { parts.reduce(Text(verbatim: "")) { $0 + ($1.slant ? Text($1.0).customAttribute(SlantMark()) : Text($1.0)) } }
    }
    private var chunks: [Chunk] {
        var runs: [Paint]
        if let paint, code.hasPrefix(painted) {
            runs = paint
            if code.count > painted.count { runs.append(Paint(text: String(code.dropFirst(painted.count)), color: 0, style: 0)) }
        } else { runs = [Paint(text: code, color: 0, style: 0)] }
        var out: [Chunk] = [], cur = Chunk(), lines = 0
        func add(_ s: Substring, _ r: Paint) {
            var a = AttributedString(s)
            a.font = .m(13, r.style & 2 != 0 ? 600 : 400)
            a.foregroundColor = C.code[r.color < C.code.count ? r.color : 0]
            cur.add(a, r.style & 1 != 0)
        }
        for r in runs {
            var rest = Substring(r.text)
            while let nl = rest.firstIndex(of: "\n") {
                lines += 1
                if lines % 60 == 0 { add(rest[..<nl], r); out.append(cur); cur = Chunk() } else { add(rest[...nl], r) }
                rest = rest[rest.index(after: nl)...]
            }
            if !rest.isEmpty { add(rest, r) }
        }
        if !cur.parts.isEmpty || out.isEmpty { out.append(cur) }
        return out
    }
}

// Buttons give a little when pressed.
struct Press: ButtonStyle {
    var scale = 0.95
    var down: () -> Void = {} // as soon as a finger is on it
    func makeBody(configuration c: Configuration) -> some View {
        c.label.scaleEffect(c.isPressed && !Move.calm ? scale : 1).opacity(c.isPressed ? 0.75 : 1)
            .animation(Move.snap, value: c.isPressed)
            .onChange(of: c.isPressed) { _, on in if on { down() } }
    }
}
