import SwiftUI

struct ChatScreen: View {
    @Environment(Store.self) private var store
    let wide: Bool
    let low: CGFloat // the space under the last row
    @Binding var frames: [Menu: CGRect]
    var body: some View {
        VStack(spacing: 0) {
            HeaderView(wide: wide, frames: $frames)
            Conversation(frames: $frames)
            Composer(wide: wide, low: low, frames: $frames)
        }
    }
}

struct HeaderView: View {
    @Environment(Store.self) private var store
    let wide: Bool
    @Binding var frames: [Menu: CGRect]
    var body: some View {
        Group {
            if wide {
                HStack(spacing: 10) {
                    Text("Wesley's Local LLM").font(.g(16, 600)).foregroundStyle(C.text)
                    project.frame(maxWidth: 240)
                    if let c = store.chat, c.isCode {
                        HStack(spacing: 6) { Image(systemName: "folder"); Text(c.cwd.baseName).foregroundStyle(C.text); Text("· " + (store.host(c.host)?.name ?? c.hostName ?? c.host ?? "")) }
                            .font(.g(13, 500)).foregroundStyle(C.muted).lineLimit(1).transition(.opacity)
                    }
                    ModelButton(frames: $frames).frame(maxWidth: 300); Spacer(); HStack(spacing: 2) { NotesButton(); settings }
                }
            } else {
                HStack(spacing: 8) {
                    Button { Haptic.tap(); UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil); withAnimation(Move.soft) { store.sideOpen = true } } label: {
                        Image(systemName: "line.3.horizontal").font(.system(size: 18, weight: .medium)).foregroundStyle(C.muted).frame(width: 42, height: 40).contentShape(Rectangle())
                            .overlay(alignment: .topTrailing) { if unseen { Dot(kind: "approval", size: 6).offset(x: -4, y: 6) } }
                    }
                    .buttonStyle(Press()).accessibilityLabel("Show chats").accessibilityIdentifier("chats")
                    project; settings
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background { ZStack { Rectangle().fill(.ultraThinMaterial); C.panel.opacity(0.75) }.ignoresSafeArea(edges: .top) }
        .overlay(alignment: .bottom) { Rectangle().fill(C.border).frame(height: 1) }
        .overlay(alignment: .bottom) { if !store.opening.isEmpty { Sweep() } }
        .zIndex(2)
    }
    // Something in another chat waits for your approval.
    private var unseen: Bool { store.list.contains { $0.waiting > 0 && $0.id != store.chat?.id } }

    private var project: some View {
        Button { Haptic.tap(); withAnimation(Move.pop) { store.menu = store.menu == .project ? nil : .project } } label: {
            HStack(spacing: 8) {
                Image(systemName: store.project.isEmpty ? "bubble.left" : "folder").font(.system(size: 14, weight: .medium)).foregroundStyle(C.accent).contentTransition(.symbolEffect(.replace))
                Text(store.project.isEmpty ? Store.general : store.project).font(.g(15, 550)).foregroundStyle(C.text).lineLimit(1).contentTransition(.opacity).id(store.project).transition(.push(from: .bottom).combined(with: .opacity))
                Spacer(minLength: 0)
                Chevron(menu: .project)
            }
            .padding(.horizontal, 12).frame(minHeight: 40).clipped()
            .background(C.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(store.menu == .project ? C.borderStrong.mixed(C.accent, 0.4) : C.borderStrong))
        }
        .buttonStyle(Press(scale: 0.98)).modifier(Anchor(menu: .project, frames: $frames)).accessibilityIdentifier("project")
        .accessibilityLabel(store.project.isEmpty ? Store.general : "Project: \(store.project)")
        #if DEBUG
        .accessibilityValue("\(store.menusKept)")
        #endif
    }
    private var settings: some View {
        Button { Haptic.tap(); store.sheet = .settings } label: { Image(systemName: "slider.horizontal.3").font(.system(size: 17)).foregroundStyle(C.muted).frame(width: 42, height: 40).contentShape(Rectangle()) }
            .buttonStyle(Press()).accessibilityLabel("Settings").accessibilityIdentifier("settings")
    }
}

// The model in use, which opens the menu of models. On a phone it's under the message box, near your
// thumb, with the notes button beside it.
struct ModelButton: View {
    @Environment(Store.self) private var store
    @Binding var frames: [Menu: CGRect]
    var tight = false // beside other things, no wider than its text
    var body: some View {
        let c = store.chip
        return Button { Haptic.tap(); store.openModelMenu() } label: {
            HStack(spacing: tight ? 7 : 9) {
                Dot(kind: c.kind)
                Text(c.text).font(.g(13, 500)).foregroundStyle(C.muted).lineLimit(1).contentTransition(.opacity).id(c.text).transition(.push(from: .bottom).combined(with: .opacity))
                if !tight { Spacer(minLength: 0) }
                Chevron(menu: .model)
            }
            .padding(.leading, tight ? 12 : 13).padding(.trailing, tight ? 10 : 12).frame(minHeight: tight ? 36 : 38).clipped()
            .background(C.chip, in: Capsule()).overlay(Capsule().strokeBorder(store.menu == .model ? C.borderStrong.mixed(C.accent, 0.4) : C.border))
        }
        .animation(Move.snap, value: c.text)
        .buttonStyle(Press(scale: 0.98)).modifier(Anchor(menu: .model, frames: $frames)).accessibilityIdentifier("model").accessibilityLabel("Model: \(c.text)")
    }
}
// Opens the project notes. It glows when the model has just changed them.
struct NotesButton: View {
    @Environment(Store.self) private var store
    @State private var glow = false
    var body: some View {
        Button { Haptic.tap(); store.sheet = .notes } label: {
            Image(systemName: "doc.text").font(.system(size: 17)).foregroundStyle(glow ? C.accent : C.muted).frame(width: 42, height: 38).contentShape(Rectangle())
                .background { Circle().fill(C.accent.opacity(glow ? 0.25 : 0)).scaleEffect(glow ? 1.1 : 0.4) }
                .symbolEffect(.bounce, value: store.notesFlash)
        }
        .buttonStyle(Press()).accessibilityLabel("Project notes").accessibilityIdentifier("notes")
        .onChange(of: store.notesFlash) { withAnimation(Move.pop) { glow = true }; Task { try? await Task.sleep(for: .seconds(1.6)); withAnimation(.easeOut(duration: 0.6)) { glow = false } } }
    }
}
struct Chevron: View {
    @Environment(Store.self) private var store
    let menu: Menu
    var body: some View {
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(C.muted).rotationEffect(.degrees(store.menu == menu ? 180 : 0)).animation(Move.snap, value: store.menu)
    }
}

// Tells the menus where their button is.
struct Anchor: ViewModifier {
    let menu: Menu
    @Binding var frames: [Menu: CGRect]
    func body(content: Content) -> some View { content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("root")) } action: { frames[menu] = $0 } }
}

// A line running along the top while another chat loads.
struct Sweep: View {
    @State private var on = false
    var body: some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, C.accent, C.accent2, .clear], startPoint: .leading, endPoint: .trailing).frame(width: g.size.width * 0.34)
                .offset(x: on ? g.size.width : -g.size.width * 0.34)
        }
        .frame(height: 2).clipped()
        .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: false)) { on = true } }
        .transition(.opacity)
    }
}

// One line of the conversation. Codepad replies are split into their steps.
enum Row: Identifiable {
    case bar, codeWelcome, welcome, message(Message), step(Message, Block, joined: Bool), checklist(Message), end(Message), undo
    var id: RowWindow.Key {
        switch self {
        case .bar: .init(s: "bar")
        case .codeWelcome: .init(s: "codeWelcome")
        case .welcome: .init(s: "welcome")
        case .message(let m): .init(s: m.id)
        case .step(let m, let b, _): .init(s: m.id, b: b.id)
        case .checklist(let m): .init(s: m.id + "-list")
        case .end(let m): .init(s: m.id + "-end")
        case .undo: .init(s: "undo")
        }
    }
}

// The conversation fades out at the top and bottom, but not the header of a code block that's up there.
private struct Fade: View {
    let pins: Pins
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 16).overlay { Color.black.opacity(pins.any ? 1 : 0) }
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 22)
        }
        .animation(Move.fade, value: pins.any)
    }
}
private struct UnderPin: ViewModifier {
    let pins: Pins
    func body(content: Content) -> some View { content.padding(.top, pins.any ? CodeBlock.head + 9 : 12).animation(Move.snap, value: pins.any) }
}

struct Conversation: View {
    @Environment(Store.self) private var store
    @Binding var frames: [Menu: CGRect]
    @State private var follower = Follower()
    @State private var around = RowWindow()
    @State private var away = false // far from the end
    @State private var long = false // the reply on screen started above it
    @State private var short = false // little room, with the keyboard open
    @State private var pins = Pins()

    private var rows: [Row] {
        var out: [Row] = []
        if store.isCode { out.append(.bar); if store.messages.isEmpty { out.append(.codeWelcome) } } else if store.messages.isEmpty { out.append(.welcome) }
        for m in store.messages {
            guard let blocks = m.blocks else { out.append(.message(m)); continue }
            // The checklist is one card, where it last changed, instead of a step for every change.
            let list = m.checklist.isEmpty ? nil : blocks.last(where: \.isList)?.id
            let shown = blocks.filter { $0.kind != .thinking && !$0.asked && (list == nil || !$0.isList || $0.id == list) && !($0.kind == .text && !$0.text.contains { !$0.isWhitespace } && !store.isStreaming(m)) }
            for (i, b) in shown.enumerated() {
                if b.id == list { out.append(.checklist(m)); continue }
                out.append(.step(m, b, joined: b.kind == .tool && i + 1 < shown.count && shown[i + 1].kind == .tool && shown[i + 1].id != list))
            }
            out.append(.end(m))
        }
        if store.chat?.rewound != nil { out.append(.undo) }
        return out
    }

    var body: some View {
        let can = store.rewindable, now = around.show(rows, chat: store.chat?.id ?? "new")
        ScrollView {
            VStack(spacing: 0) {
                Color.clear.frame(height: now.above)
                ForEach(now.rows) { r in
                    row(r, can).frame(maxWidth: 800).frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { around.measured(r.id, $0) }
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                }
                Color.clear.frame(height: now.below)
            }
            .padding(.horizontal, 14).padding(.top, RowWindow.lead).padding(.bottom, 14)
            .id(store.chat?.id ?? "new")
            .background(ScrollFinder(follower: follower))
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(store.messages.isEmpty ? .center : .top, for: .alignment)
        .scrollDismissesKeyboard(.interactively)
        .onGeometryChange(for: Bool.self) { $0.size.height < 430 } action: { s in withAnimation(Move.soft) { short = s } }
        .onAppear {
            follower.onAway = { a in withAnimation(Move.snap) { away = a } }
            follower.onMove = { [around] v in around.fit(top: v.contentOffset.y + v.adjustedContentInset.top, screen: v.bounds.height, width: v.bounds.width) }
            around.move = { [follower] y in follower.shift(y) }
            around.onLong = { l in withAnimation(Move.snap) { long = l } }
        }
        .onChange(of: store.scrollTick) { follower.toEnd() }
        .onChange(of: store.chat?.id) { follower.open() }
        .environment(pins)
        .mask { Fade(pins: pins) }
        .opacity(store.opening.isEmpty ? 1 : 0.5)
        .overlay(alignment: .bottom) {
            if away, !store.messages.isEmpty {
                jump("Latest", "arrow.down", dot: store.running) { follower.toEnd() }
                    .padding(.bottom, 12).accessibilityIdentifier("latest")
                    .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            if long, !store.messages.isEmpty {
                jump("Start of reply", "arrow.up") { if let place = around.startOfReply() { follower.go(to: place) } }
                    .modifier(UnderPin(pins: pins)).accessibilityIdentifier("replyStart")
                    .transition(.scale(scale: 0.7, anchor: .top).combined(with: .opacity))
            }
        }
        .contentShape(Rectangle())
    }

    // A button that floats over the conversation and scrolls it. Touching it stops a page that is still
    // moving, so the button can't slip away before the finger is up.
    private func jump(_ text: String, _ icon: String, dot: Bool = false, _ go: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); go() } label: {
            HStack(spacing: 7) {
                if dot { Dot(kind: "running", size: 7) }
                Text(text); Image(systemName: icon).font(.system(size: 11, weight: .bold))
            }
            .font(.g(13, 550)).foregroundStyle(C.text).padding(.horizontal, 16).frame(minHeight: 36)
            .background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(C.borderStrong)).shadow(color: C.shadow, radius: 14, y: 6)
        }
        .buttonStyle(Press(down: { follower.halt() }))
        #if DEBUG
        .accessibilityValue("\(Follower.halts)")
        #endif
    }

    @ViewBuilder private func row(_ r: Row, _ can: Set<String>) -> some View {
        switch r {
        case .bar: SessionBar(frames: $frames).padding(.bottom, 22)
        case .codeWelcome: CodeWelcome(short: short)
        case .welcome: Welcome(short: short)
        case .undo: UndoRow().padding(.bottom, 20)
        case .step(let m, let b, let joined): StepRow(m: m, b: b, joined: joined).opacity(m.archived ? 0.45 : 1)
        case .checklist(let m): Checklist(m: m).opacity(m.archived ? 0.45 : 1)
        case .end(let m): ReplyEnd(m: m).padding(.bottom, 28).opacity(m.archived ? 0.45 : 1)
        case .message(let m):
            Group {
                switch m.role {
                case "user": UserRow(m: m, canRewind: can.contains(m.id))
                case "summary": SummaryRow(m: m)
                case "aside": AsideRow(m: m)
                case "assistant": ReplyRow(m: m)
                default: InfoRow(m: m)
                }
            }
            .padding(.bottom, 28).opacity(m.archived ? 0.45 : 1)
        }
    }
}
