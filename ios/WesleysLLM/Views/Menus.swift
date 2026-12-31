import SwiftUI

// The menus of the header, the session bar and the row under the message box, in the site's style. They
// grow out of their button, downwards, or upwards if there's no room below it; choosing slides the highlight to the new row before the menu closes.
struct MenuLayer: View {
    @Environment(Store.self) private var store
    let frames: [Menu: CGRect]
    let screen: CGSize
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let m = store.menu, let f = frames[m] {
                Color.black.opacity(0.001).ignoresSafeArea().onTapGesture { close() }.accessibilityLabel("Close menu").accessibilityAddTraits(.isButton)
                let w = min(m == .project ? 340 : 390, screen.width - 16)
                let x = max(8, min(f.minX, screen.width - w - 8)), below = screen.height - f.maxY - 20, above = f.minY - 14
                let up = below < 260 && above > below
                Group {
                    switch m {
                    case .project: ProjectMenu(close: close)
                    case .model: ModelMenu(close: close)
                    case .mode: ModeMenu(close: close)
                    case .sessionModel: SessionModelMenu(close: close)
                    }
                }
                .frame(width: w).frame(maxHeight: min(560, max(200, up ? above : below)), alignment: .top).fixedSize(horizontal: false, vertical: true)
                .background(C.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(C.borderStrong))
                .shadow(color: C.shadow, radius: 34, y: 18)
                .frame(height: up ? max(0, f.minY - 6) : nil, alignment: .bottom)
                .offset(x: x, y: up ? 0 : f.maxY + 6)
                .transition(.asymmetric(insertion: .scale(scale: 0.86, anchor: up ? UnitPoint(x: f.midX / w, y: 1) : UnitPoint(x: max(0, min(1, (f.midX - x) / w)) * w / screen.width + x / screen.width, y: (f.maxY + 6) / screen.height)).combined(with: .opacity), removal: .opacity.combined(with: .scale(scale: 0.96, anchor: up ? .bottom : .top))))
                .id(m)
            }
        }
        .frame(width: screen.width, height: screen.height, alignment: .topLeading)
        .allowsHitTesting(store.menu != nil)
        .animation(Move.pop, value: store.menu)
    }
    private func close() { withAnimation(Move.snap) { store.menu = nil } }
}

struct MenuRow<Lead: View>: View {
    let title: String
    var sub = "", warn = ""
    var on = false
    var off = false
    var tint: Color = C.text
    var index = 0
    var ns: Namespace.ID?
    @ViewBuilder var lead: Lead
    let tap: () -> Void
    @State private var shown = false
    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                lead
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title).font(.g(14.5, 600)).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
                    if !sub.isEmpty { Text(sub).font(.g(12.5)).foregroundStyle(C.muted).fixedSize(horizontal: false, vertical: true) }
                    if !warn.isEmpty { Text(warn).font(.g(12.5)).foregroundStyle(C.warn).fixedSize(horizontal: false, vertical: true) }
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if on { Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(C.accent).transition(.scale(scale: 0.3).combined(with: .opacity)) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 48)
            .background {
                if on {
                    if let ns { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.accentSoft).matchedGeometryEffect(id: "on", in: ns) } else { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(C.accentSoft) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Press(scale: 0.98)).disabled(off).opacity(off && !on ? 0.55 : 1)
        .opacity(shown ? 1 : 0).offset(y: shown ? 0 : -8)
        .onAppear { withAnimation(Move.calm ? nil : .spring(response: 0.34, dampingFraction: 0.8).delay(Double(min(index, 9)) * 0.022)) { shown = true } }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// Shows the choice for a moment, then closes.
@MainActor private func choose(_ id: String, _ store: Store, _ close: @escaping () -> Void) {
    Haptic.pick()
    withAnimation(Move.snap) { store.menuPick = id }
    let turn = store.menuTurn
    Task { try? await Task.sleep(for: .milliseconds(Move.calm ? 0 : 210)); if store.menuTurn == turn { close() } }
}

struct ProjectMenu: View {
    @Environment(Store.self) private var store
    let close: () -> Void
    #if DEBUG
    @State private var used = 0 // the opening this same menu was last used in
    #endif
    @Namespace private var ns
    var body: some View {
        let on = store.menuPick ?? store.project
        VStack(spacing: 0) {
            row("", 0, on).padding(6)
            Rectangle().fill(C.border).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text("PROJECTS").font(.g(11, 650)).tracking(0.8).foregroundStyle(C.faint).padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 5)
                    if store.projects.isEmpty { Text(store.access == "off" ? "Projects are for Codepad, which is turned off for you." : "No projects yet.").font(.g(13)).foregroundStyle(C.muted).padding(.horizontal, 12).padding(.bottom, 10) }
                    ForEach(Array(store.projects.enumerated()), id: \.element.id) { i, p in row(p.name, i + 1, on) }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
            .scrollBounceBehavior(.basedOnSize)
            if store.access != "off" {
                Rectangle().fill(C.border).frame(height: 1)
                MenuRow(title: "New project…", tint: C.accent, index: min(store.projects.count, 8) + 2, lead: { Image(systemName: "plus").font(.system(size: 14, weight: .bold)).foregroundStyle(C.accent).frame(width: 20) }) { close(); store.sheet = .project }
                    .padding(6)
            }
        }
    }
    private func row(_ name: String, _ i: Int, _ on: String) -> some View {
        let n = store.list.filter { !$0.isCode && ($0.project ?? "") == name }.count
        let p = store.projects.first { $0.name == name }
        let last = p.map { !$0.hasNotes } == true ? (n > 0 ? "no notes yet" : "No chats or notes yet") : !name.isEmpty && n == 0 ? "No chats yet" : ""
        let sub = [name.isEmpty ? "Not part of a project" : "", n > 0 ? "\(n) chat\(n == 1 ? "" : "s")" : "", last].filter { !$0.isEmpty }.joined(separator: " · ")
        return MenuRow(title: name.isEmpty ? Store.general : name, sub: sub, on: on == name, index: i, ns: ns, lead: {
            Image(systemName: name.isEmpty ? "bubble.left" : "folder").font(.system(size: 15, weight: .medium)).foregroundStyle(on == name ? C.accent : C.muted).frame(width: 20)
        }) {
            guard store.menuPick == nil else { return }
            #if DEBUG
            if used != 0, used != store.menuTurn { store.menusKept += 1 }
            used = store.menuTurn
            #endif
            choose(name, store, close)
            store.switchProject(name) // at once: the chats change while the menu closes
        }
    }
}

struct ModelMenu: View {
    @Environment(Store.self) private var store
    let close: () -> Void
    @Namespace private var ns
    var body: some View {
        let on = store.menuPick ?? (store.inTerminal ? "" : store.currentModel), why = store.switchBlocked
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(store.models.enumerated()), id: \.element.id) { i, m in
                    let loading = store.loadingNow == m.id
                    MenuRow(title: m.id, sub: sub(m, loading), warn: m.id != on && why.isEmpty && store.needsCompact(m.id) ? "This chat (\(kTok(store.usage.used))) is compacted first to fit" : "", on: m.id == on, off: !why.isEmpty, index: i, ns: ns, lead: { Dot(kind: loading ? "busy" : m.loaded == true ? "ok" : "").frame(width: 16) }) {
                        guard store.menuPick == nil else { return }
                        choose(m.id, store, close)
                        Task { await store.pick(model: m.id) }
                    }
                }
                if !on.isEmpty, let t = store.model(on)?.thinking { ThinkRow(model: on, t: t) }
                if !why.isEmpty || store.models.isEmpty {
                    Rectangle().fill(C.border).frame(height: 1).padding(.top, 4)
                    Text(why.isEmpty ? "No models found on your PC." : why).font(.g(12.5)).foregroundStyle(C.muted).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
            .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
    private func sub(_ m: ModelInfo, _ loading: Bool) -> String {
        [m.second != nil && m.gpu != nil ? "Secondary model on the \(m.gpu!)" : "", m.size.map { kTok($0) + " context" } ?? "",
         loading ? "loading…" : m.loaded == true ? "loaded" : m.loaded == false ? "not loaded" : "", loading ? "" : m.note ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

// How much the model in use thinks before it answers.
private struct ThinkRow: View {
    @Environment(Store.self) private var store
    let model: String, t: Thinking
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Rectangle().fill(C.border).frame(height: 1).padding(.top, 4).padding(.bottom, 3)
            Text("Thinking").font(.g(14.5, 600)).foregroundStyle(C.text).padding(.horizontal, 6)
            Segments(options: t.levels.map { ($0, Thinking.label[$0] ?? $0) }, value: t.now) { l in Task { await store.think(l, model: model) } }
            Text((Thinking.label[t.usual].map { "Normally \($0.lowercased()). " } ?? "") + "More thinking is slower and helps with hard questions. After a change, a long conversation takes longer to answer once.")
                .font(.g(12.5)).foregroundStyle(C.muted).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 6)
        }
        .padding(.horizontal, 6).padding(.bottom, 8)
    }
}

struct ModeMenu: View {
    @Environment(Store.self) private var store
    let close: () -> Void
    @Namespace private var ns
    var body: some View {
        let cur = store.chat?.mode ?? "default", on = store.menuPick ?? cur
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array((["default", "acceptEdits", "allowAll", "plan"] + (cur == "yolo" ? ["yolo"] : [])).enumerated()), id: \.element) { i, m in
                    MenuRow(title: Mode.label[m] ?? m, sub: Mode.help(m, note: store.inTerminal, own: store.access == "own"), on: on == m, off: m == "yolo", index: i, ns: ns, lead: { EmptyView() }) {
                        guard store.menuPick == nil else { return }
                        choose(m, store, close)
                        if m != cur { Task { await store.setSessionMode(m) } }
                    }
                }
            }
            .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

struct SessionModelMenu: View {
    @Environment(Store.self) private var store
    let close: () -> Void
    @Namespace private var ns
    var body: some View {
        let cur = store.currentModel, on = store.menuPick ?? cur
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(store.models.enumerated()), id: \.element.id) { i, m in
                    row(m.id, m.id, [m.size.map { kTok($0) + " context" } ?? "", m.loaded == true ? "loaded" : "not loaded", m.note ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), i, on, cur)
                }
                if !cur.isEmpty, store.model(cur) == nil { row(cur, cur, "", store.models.count, on, cur) }
            }
            .padding(6)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
    private func row(_ id: String, _ title: String, _ sub: String, _ i: Int, _ on: String, _ cur: String) -> some View {
        MenuRow(title: title, sub: sub, on: on == id, index: i, ns: ns, lead: { EmptyView() }) {
            guard store.menuPick == nil else { return }
            choose(id, store, close)
            if id != cur { Task { await store.setSessionModel(id) } }
        }
    }
}
