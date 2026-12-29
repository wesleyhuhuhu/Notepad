import SwiftUI

// Things slide in one after another.
struct Rise: ViewModifier {
    let step: Int
    @State private var on = false
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0).offset(y: on ? 0 : 14).blur(radius: on ? 0 : 4)
            .onAppear { withAnimation(Move.calm ? nil : .spring(response: 0.6, dampingFraction: 0.85).delay(Double(step) * 0.07)) { on = true } }
    }
}

struct Welcome: View {
    @Environment(Store.self) private var store
    let short: Bool
    private struct Start: Identifiable { var id: String { name }; let name: String, sub: String, icon: String, text: String? }
    var body: some View {
        let p = store.projects.first { $0.name == store.project }, g = store.greeting
        VStack(spacing: 0) {
            Orb(size: 150).scaleEffect(short ? 0.56 : 1).frame(width: 150, height: short ? 84 : 150).modifier(Rise(step: 0)).padding(.bottom, -4)
            if store.project.isEmpty {
                (Text(g.hello + (g.name.isEmpty ? "" : ", ")).foregroundColor(C.text) + Text(g.name).foregroundStyle(C.name))
                    .font(.g(30, 600)).tracking(-1).multilineTextAlignment(.center).modifier(Rise(step: 1)).accessibilityIdentifier("greeting")
                Text(store.access == "off" ? "What are we working on?" : "What are we working on? Pick a project at the top to share its notes and code.").modifier(Sub()).modifier(Rise(step: 2))
            } else {
                Text(store.project).font(.g(30, 600)).tracking(-1).foregroundStyle(C.text).multilineTextAlignment(.center).modifier(Rise(step: 1))
                Text(p?.hasNotes == false ? "This project doesn't have notes yet. The model can read the code and write them." : "The model reads this project's notes and the global notes on every message, and can look at the project's files.").modifier(Sub()).modifier(Rise(step: 2))
                VStack(spacing: 8) {
                    if p?.hasNotes == false { Button("Generate project notes from code") { store.generateNotes() }.buttonStyle(Primary()) } else { Button("Refresh project notes from code") { store.generateNotes() }.buttonStyle(Plain()) }
                    Button("Open project notes") { store.sheet = .notes }.buttonStyle(Plain())
                }
                .padding(.top, 18).modifier(Rise(step: 3))
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(starts) { s in
                    Button {
                        Haptic.tap()
                        if let t = s.text { store.input = t; store.focusInput += 1 } else { store.newSession() }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: s.icon).font(.system(size: 15, weight: .medium)).foregroundStyle(C.accent).frame(width: 20)
                            Text(s.name).font(.g(13.5, 550)).foregroundStyle(C.text).lineLimit(1).minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).frame(minHeight: 48)
                        .background(C.panel.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(C.border))
                    }
                    .buttonStyle(Press()).accessibilityHint(s.sub)
                }
            }
            .frame(maxWidth: 560).padding(.top, 22).modifier(Rise(step: 4))
        }
        .frame(maxWidth: 620).padding(.vertical, 6)
        .id(store.project)
    }
    private var starts: [Start] {
        store.project.isEmpty ? [
            Start(name: "Explain something", sub: "From the basics up", icon: "lightbulb", text: "Explain this to me, starting from the basics: "),
            Start(name: "Write some code", sub: "A script, a page, a fix", icon: "chevron.left.forwardslash.chevron.right", text: "Write code that "),
            Start(name: "Search the web", sub: "With links to the sources", icon: "globe", text: "Search the web and tell me, with sources: "),
            store.access == "off" ? better : Start(name: "Work in a folder", sub: "Start a Codepad session", icon: "terminal", text: nil),
        ] : [
            Start(name: "Explain the code", sub: "How the parts fit together", icon: "rectangle.split.2x1", text: "Explain how this project is put together: the main parts, and how they work with each other."),
            Start(name: "Find a bug", sub: "Describe what goes wrong", icon: "ladybug", text: "Help me find a bug in this project. What happens: "),
            Start(name: "Plan a change", sub: "Steps before any code", icon: "list.bullet", text: "Plan this change to the project, step by step, before writing any code: "),
            store.access == "off" ? better : Start(name: "Work in the folder", sub: "Start a Codepad session", icon: "terminal", text: nil),
        ]
    }
    private var better: Start { Start(name: "Improve my writing", sub: "Clearer, with the same meaning", icon: "pencil.line", text: "Make this text clearer and shorter without changing what it says: ") }
}
struct Sub: ViewModifier { func body(content: Content) -> some View { content.font(.g(15)).foregroundStyle(C.muted).lineSpacing(4).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 10).padding(.horizontal, 8) } }

struct CodeWelcome: View {
    let short: Bool
    var body: some View {
        VStack(spacing: 0) {
            Orb(size: 140).scaleEffect(short ? 0.56 : 1).frame(width: 140, height: short ? 78 : 140).modifier(Rise(step: 0))
            Text("Codepad").font(.g(30, 600)).tracking(-1).foregroundStyle(C.text).modifier(Rise(step: 1))
            Text("Tell it what to do in this folder. It asks here before running commands or changing files.").modifier(Sub()).modifier(Rise(step: 2))
        }
        .padding(.bottom, 30)
    }
}

struct UserRow: View {
    @Environment(Store.self) private var store
    let m: Message
    let canRewind: Bool
    @State private var on = false
    @State private var exact = false
    @State private var busy = false
    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            VStack(alignment: .trailing, spacing: 8) {
                if !m.attachments.isEmpty {
                    Flow(spacing: 8, trailing: true) { ForEach(m.attachments) { a in Thumb(image: a.thumb, name: a.name, file: a.kind == "file", badge: a.kind == "video" ? "▶ \(a.frames) frames" : a.badge) } }
                }
                if !m.content.isEmpty { Text(verbatim: m.content).font(.g(15.5)).foregroundStyle(C.text).lineSpacing(5) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(C.bubble, in: shape).overlay(shape.strokeBorder(C.accent.opacity(0.18)))
            .contentShape(.contextMenuPreview, shape)
            .contextMenu { TextActions(text: m.content); if canRewind { Button("Rewind to here", systemImage: "arrow.counterclockwise") { rewind() } } }
            .padding(.leading, 44)
            .scaleEffect(on ? 1 : 0.86, anchor: .bottomTrailing).offset(y: on ? 0 : 26)
            HStack(spacing: 4) {
                if canRewind {
                    Button(action: rewind) {
                        HStack(spacing: 4) { Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold)).symbolEffect(.rotate, value: busy); Text("Rewind") }
                            .font(.g(12, 500)).foregroundStyle(C.muted).padding(.horizontal, 8).frame(minHeight: 30).contentShape(Rectangle())
                    }
                    .buttonStyle(Press()).disabled(busy).accessibilityHint("Go back to before this message, and edit it").accessibilityIdentifier("rewind")
                    .transition(.opacity)
                }
                if let at = m.at {
                    TimelineView(.periodic(from: .now, by: 30)) { t in
                        Text(exact ? exactTime(at) : timeAgo(at, now: t.date)).font(.g(12)).monospacedDigit().foregroundStyle(C.muted).contentTransition(.numericText())
                    }
                    .onTapGesture { withAnimation(Move.snap) { exact.toggle() } }
                }
            }
            .padding(.trailing, 4).opacity(on ? 1 : 0)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onAppear {
            guard !on else { return }
            if m.fresh { withAnimation(Move.pop) { on = true }; m.fresh = false } else { on = true }
        }
    }
    private var shape: UnevenRoundedRectangle { UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous) }
    private func rewind() { Haptic.firm(); busy = true; Task { await store.rewind(to: m); busy = false } }
}

struct TextActions: View {
    let text: String
    var step: Block? // for one that may not be here whole yet, and the reply it's in
    var of: Message?
    var body: some View {
        Button("Copy", systemImage: "doc.on.doc") { with { UIPasteboard.general.string = $0 } }
        Button("Select text", systemImage: "selection.pin.in.out") { with { Selecting.show($0) } }
        if step?.later != true { ShareLink(item: text) { Label("Share", systemImage: "square.and.arrow.up") } } else { Button("Share", systemImage: "square.and.arrow.up") { with { Selecting.share($0) } } }
    }
    private func with(_ go: @escaping @MainActor (String) -> Void) {
        guard let step, let of, step.later else { return go(text) }
        Task { if await Store.shared.fill(of) { go(step.whole) } }
    }
}
// iOS copies whole paragraphs of native text at most, so parts are selected in a plain copy.
@MainActor enum Selecting {
    static func show(_ text: String) {
        let v = UITextView()
        v.text = text; v.isEditable = false; v.font = Geist.ui(16); v.textColor = UIColor(C.text); v.backgroundColor = UIColor(C.panel)
        v.textContainerInset = UIEdgeInsets(top: 18, left: 14, bottom: 30, right: 14); v.alwaysBounceVertical = true
        let c = UIViewController()
        c.view = v; c.title = "Select text"
        let n = UINavigationController(rootViewController: c)
        c.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { _ in n.dismiss(animated: true) })
        n.overrideUserInterfaceStyle = Store.shared.theme == "light" ? .light : Store.shared.theme == "dark" ? .dark : .unspecified
        n.sheetPresentationController?.detents = [.medium(), .large()]
        present(n)
    }
    static func share(_ text: String) { present(UIActivityViewController(activityItems: [text], applicationActivities: nil)) }
    private static func present(_ c: UIViewController) {
        var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        while let p = top?.presentedViewController { top = p }
        // On an iPad the share sheet has to point at something.
        if c is UIActivityViewController, let v = top?.view, let pop = c.popoverPresentationController { pop.sourceView = v; pop.sourceRect = CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1); pop.permittedArrowDirections = [] }
        top?.present(c, animated: true)
    }
}

struct InfoRow: View {
    let m: Message
    var body: some View {
        Text(verbatim: m.content).font(.g(13)).foregroundStyle(C.muted).lineSpacing(3).multilineTextAlignment(.center)
            .padding(.horizontal, 14).padding(.vertical, 7).background(C.chip, in: RoundedRectangle(cornerRadius: 13, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(C.border))
            .frame(maxWidth: .infinity)
    }
}

struct SummaryRow: View {
    @Bindable var m: Message
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { Haptic.tap(); withAnimation(Move.soft) { m.summaryOpen.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).rotationEffect(.degrees(m.summaryOpen ? 90 : 0))
                    Text(head).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.g(13, 500)).foregroundStyle(C.muted).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if m.summaryOpen { MarkdownBody(model: m.body, text: m.content, size: 14).padding(.top, 12).transition(.opacity) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(C.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(C.borderStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .clipped()
    }
    private var head: String {
        "Context compacted\(m.auto ? " automatically" : "") · \(m.count) earlier message\(m.count == 1 ? "" : "s") summarized" + (m.tokensBefore > 0 ? " · about \(kTok(m.tokensBefore)) → \(kTok(m.tokensAfter)) tokens" : "") + (m.progressSaved ? " · progress saved to project notes" : "")
    }
}

struct AsideRow: View {
    @Environment(Store.self) private var store
    let m: Message
    var body: some View {
        let waiting = m.state == "pending"
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: 12, weight: .bold))
                Text("Side question").font(.g(12, 600))
                Text("not part of the conversation" + (m.state == "done" && m.seconds != nil ? " · \(m.seconds!.formatted()) s" : "")).font(.g(12)).foregroundStyle(C.muted).lineLimit(1)
                Spacer(minLength: 0)
                Button { Haptic.tap(); store.dismiss(aside: m) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(C.muted).frame(width: 32, height: 32).contentShape(Rectangle()) }
                    .buttonStyle(Press()).padding(.vertical, -6).padding(.trailing, -8).accessibilityLabel("Remove this side question").accessibilityIdentifier("dismissAside")
            }
            .foregroundStyle(C.accent)
            Text(verbatim: m.question).font(.g(15.5, 550)).foregroundStyle(C.text).lineSpacing(3).padding(.top, 6)
            if !m.content.isEmpty { MarkdownBody(model: m.body, text: m.content, live: waiting, size: 15).padding(.top, 7).contextMenu { TextActions(text: m.content) } }
            if waiting, m.content.isEmpty { Text(m.waits ? "Waiting for the current step, then answering…" : "Answering…").font(.g(13)).foregroundStyle(C.muted).modifier(Pulse(low: 0.4, time: 0.7)).padding(.top, 7) }
            if !m.error.isEmpty { Text(m.error).font(.g(13)).foregroundStyle(C.bad).padding(.top, 7) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 13)
        .background(C.panel.mixed(C.accentSoft, 0.45), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(C.borderStrong.mixed(C.accent, 0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
}

struct UndoRow: View {
    @Environment(Store.self) private var store
    @State private var busy = false
    var body: some View {
        let n = store.chat?.rewound?.filter { $0.role == "user" }.count ?? 0
        HStack(spacing: 10) {
            Text("Rewound \(n) message\(n == 1 ? "" : "s")." + (store.isCode ? " Files Codepad changed stay as they are." : "")).font(.g(13)).foregroundStyle(C.muted).fixedSize(horizontal: false, vertical: true)
            Button("Undo") { busy = true; Haptic.tap(); Task { await store.undoRewind(); busy = false } }.buttonStyle(Plain()).disabled(busy).accessibilityIdentifier("undo")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6).background(C.chip, in: RoundedRectangle(cornerRadius: 15, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(C.border))
        .frame(maxWidth: .infinity)
    }
}

// An ordinary chat's reply.
struct ReplyRow: View {
    @Environment(Store.self) private var store
    let m: Message
    var body: some View {
        let live = store.isStreaming(m), s = m.split
        // The menu is the same while it's being written, and Thinking stays out of it: otherwise iOS takes
        // the whole reply for that button once it's done (VoiceOver would, too).
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if !m.tools.isEmpty { Flow(spacing: 6) { ForEach(m.tools) { ToolChip(t: $0).transition(.scale(scale: 0.8).combined(with: .opacity)) } }.padding(.bottom, 10) }
                if !s.content.isEmpty || live { MarkdownBody(model: m.body, text: s.content, live: live) }
                if !m.error.isEmpty { Text(m.error).font(.g(14)).foregroundStyle(C.bad).padding(.top, 6) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .contextMenu { TextActions(text: s.content) }
            Foot(m: m, text: live ? "" : statsText(m.stats), parts: s.reasoning.isEmpty && !m.later ? [] : [Thought(text: s.reasoning, then: "")], live: live && s.content.isEmpty)
                .accessibilityElement(children: .contain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ToolChip: View {
    let t: ToolCall
    @State private var why = false
    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let ok = t.ok { Image(systemName: ok ? "checkmark" : "xmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(ok ? C.ok : C.bad).transition(.scale(scale: 0.3).combined(with: .opacity)) } else { Spinner(size: 11) }
            }
            .frame(width: 12)
            Text(t.label).font(.g(12.5)).foregroundStyle(C.muted).lineLimit(1)
        }
        .padding(.horizontal, 11).frame(minHeight: 28).background(C.chip, in: Capsule()).overlay(Capsule().strokeBorder(C.border))
        .onTapGesture { if t.ok == false, !t.result.isEmpty { why = true } }
        .popover(isPresented: $why) { Tip(text: t.result) }
    }
}
struct Tip: View {
    let text: String
    var body: some View { Text(text.prefix(1500)).font(.g(13, 500)).foregroundStyle(C.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true).padding(14).frame(maxWidth: 320).presentationCompactAdaptation(.popover).presentationBackground(C.panel) }
}

struct Thought: Equatable { let text: String, then: String }

// The line under a reply: its stats, a small link to what the model thought, and Copy. Under the
// last one also Try again, and its earlier versions.
struct Foot: View {
    @Environment(Store.self) private var store
    @Bindable var m: Message
    let text: String
    let parts: [Thought]
    let live: Bool
    @State private var copied = false
    var body: some View {
        let done = !store.isStreaming(m), copy = done && m.hasAnswer, again = done && store.retryable == m.id
        if !text.isEmpty || !parts.isEmpty || copy || again {
            VStack(alignment: .leading, spacing: 8) {
                Flow(spacing: 0) {
                    if !text.isEmpty { Text(text).font(.g(12)).monospacedDigit().foregroundStyle(C.faint).fixedSize(horizontal: false, vertical: true).padding(.leading, 7).padding(.trailing, 4).transition(.opacity) }
                    if !parts.isEmpty {
                        Button {
                            Haptic.tap()
                            // Without the keyboard there's room for them, and this button stays on screen.
                            if !m.thoughtsOpen { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                            withAnimation(Move.soft) { m.thoughtsOpen.toggle() }
                            if m.thoughtsOpen, m.later { Task { await store.fill(m) } }
                        } label: {
                            HStack(spacing: 4) { Text(parts.count > 1 ? "Thinking (\(parts.count))" : "Thinking").contentTransition(.numericText()); Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(m.thoughtsOpen ? 90 : 0)) }
                                .font(.g(12, 500)).foregroundStyle(m.thoughtsOpen ? C.accent : C.faint).padding(.horizontal, 7).frame(minHeight: 28)
                                .background(m.thoughtsOpen ? C.accentSoft : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous)).contentShape(Rectangle())
                        }
                        .buttonStyle(Press()).accessibilityValue(m.thoughtsOpen ? "open" : "closed").accessibilityIdentifier("thinking")
                    }
                    if copy {
                        small(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc", "copyReply", copied ? C.ok : C.muted) {
                            UIPasteboard.general.string = m.answer
                            withAnimation(Move.snap) { copied = true }
                            Task { try? await Task.sleep(for: .seconds(1.6)); withAnimation(Move.snap) { copied = false } }
                        }
                        .accessibilityLabel(copied ? "Reply copied" : "Copy the reply")
                    }
                    if again {
                        HStack(spacing: 0) {
                            small("Try again", "arrow.clockwise", "again") { Task { await store.tryAgain(m) } }
                            if store.models.count > 1 { others }
                        }
                        .transition(.opacity)
                        if m.versions > 1 { versions.transition(.opacity) }
                    }
                }
                .padding(.leading, -7)
                if m.thoughtsOpen, !parts.isEmpty {
                    LongText(parts: m.later ? [.init(text: "Loading…")] : parts.map { .init(text: $0.text.trimmed, note: $0.then.isEmpty ? "" : "→ " + $0.then) }, color: C.muted, inset: UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 0), follow: live)
                    .overlay(alignment: .leading) { Rectangle().fill(C.border.mixed(C.accent, 0.35)).frame(width: 2) }
                    .transition(.opacity)
                }
            }
            .padding(.top, 8)
        }
    }
    private func small(_ title: String, _ icon: String, _ id: String, _ color: Color = C.muted, _ go: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); go() } label: {
            HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).contentTransition(.symbolEffect(.replace)); if !title.isEmpty { Text(title) } }
                .font(.g(12, 500)).foregroundStyle(color).padding(.horizontal, 7).frame(minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(Press()).accessibilityIdentifier(id)
    }
    private var others: some View {
        SwiftUI.Menu {
            ForEach(store.models.filter { $0.id != store.currentModel }) { o in
                let long = store.needsCompact(o.id)
                Button { Haptic.tap(); Task { await store.tryAgain(m, with: o.id) } } label: {
                    Text("Try again with \(o.id)")
                    Text(long ? "This chat is too long for it" : o.second != nil ? "Secondary model, for your chats on this device" : (o.loaded == true ? "" : "Loads first, about 30 seconds. ") + "All conversations use it from then on")
                }
                .disabled(long)
            }
        } label: { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(C.muted).frame(width: 26, height: 32).contentShape(Rectangle()) }
            .accessibilityLabel("Try again with another model").accessibilityIdentifier("againWith")
    }
    private var versions: some View {
        HStack(spacing: 0) {
            small("", "chevron.left", "earlier") { Task { await store.show(version: m.version - 1, of: m) } }.disabled(m.version == 0).opacity(m.version == 0 ? 0.35 : 1).accessibilityLabel("Earlier answer")
            Text("\(m.version + 1) / \(m.versions)").font(.g(12, 500)).monospacedDigit().foregroundStyle(C.muted).contentTransition(.numericText()).accessibilityIdentifier("version")
            small("", "chevron.right", "later") { Task { await store.show(version: m.version + 1, of: m) } }.disabled(m.version == m.versions - 1).opacity(m.version == m.versions - 1 ? 0.35 : 1).accessibilityLabel("Later answer")
            if !m.model.isEmpty { Text(m.model).font(.g(12)).foregroundStyle(C.faint).lineLimit(1).padding(.leading, 2) }
        }
    }
}

// ---- pictures and files
struct Thumb: View {
    let image: UIImage?, name: String, file: Bool, badge: String
    var bad = false
    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else if file {
                VStack(spacing: 4) { Image(systemName: "doc.text").font(.system(size: 22)); Text(name).font(.g(11)).lineLimit(3).multilineTextAlignment(.center) }.foregroundStyle(C.muted).padding(6)
            } else { C.chip }
        }
        .frame(width: 88, height: 88).background(C.chip).clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(bad ? C.bad : C.border, lineWidth: bad ? 2 : 1))
        .overlay(alignment: .bottomLeading) { if !badge.isEmpty { Text(badge).font(.g(11)).foregroundStyle(.white).lineLimit(1).padding(.horizontal, 7).padding(.vertical, 2).background(.black.opacity(0.6), in: Capsule()).padding(5) } }
        .accessibilityLabel(name)
    }
}

// Lays things out in lines, like words.
struct Flow: Layout {
    var spacing: CGFloat = 6
    var trailing = false
    private func lines(_ w: CGFloat, _ s: Subviews) -> [(range: Range<Int>, sizes: [CGSize], w: CGFloat, h: CGFloat)] {
        var out: [(Range<Int>, [CGSize], CGFloat, CGFloat)] = [], start = 0, sizes: [CGSize] = [], x: CGFloat = 0, h: CGFloat = 0
        for i in s.indices {
            var z = s[i].sizeThatFits(.unspecified)
            if z.width > w { z = CGSize(width: w, height: s[i].sizeThatFits(ProposedViewSize(width: w, height: nil)).height) } // more than a line: nothing beside it
            if !sizes.isEmpty, x + spacing + z.width > w { out.append((start..<i, sizes, x, h)); start = i; sizes = []; x = 0; h = 0 }
            x += (sizes.isEmpty ? 0 : spacing) + z.width; h = max(h, z.height); sizes.append(z)
        }
        if !sizes.isEmpty { out.append((start..<s.count, sizes, x, h)) }
        return out
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let l = lines(proposal.width ?? .infinity, subviews)
        return CGSize(width: l.map(\.w).max() ?? 0, height: l.reduce(0) { $0 + $1.h } + spacing * CGFloat(max(0, l.count - 1)))
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = b.minY
        for l in lines(b.width, subviews) {
            var x = trailing ? b.maxX - l.w : b.minX
            for (i, z) in zip(l.range, l.sizes) { subviews[i].place(at: CGPoint(x: x, y: y + (l.h - z.height) / 2), proposal: ProposedViewSize(z)); x += z.width + spacing }
            y += l.h + spacing
        }
    }
}
