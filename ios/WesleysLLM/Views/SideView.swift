import SwiftUI

struct SideView: View {
    @Environment(Store.self) private var store
    let wide: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { Haptic.tap(); store.newChat(); store.focusInput += 1 } label: { Label("New chat", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(Primary()).accessibilityIdentifier("newChat")
                Button { Haptic.tap(); store.sheet = .codepad } label: { Label("Codepad", systemImage: "terminal").frame(maxWidth: .infinity) }
                    .buttonStyle(Plain()).accessibilityIdentifier("newCodepad")
            }
            .labelStyle(Tight())
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            if let u = store.status?.user {
                HStack(spacing: 8) {
                    Text(u.name.prefix(1).uppercased()).font(.g(11, 650)).foregroundStyle(.white).frame(width: 22, height: 22).background(C.fill, in: Circle())
                    (Text("Signed in as ") + Text(u.name).font(.g(12.5, 600)).foregroundColor(C.text)).font(.g(12.5)).foregroundStyle(C.muted).lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 4)
                let views = store.viewOptions
                if views.count > 1 { Segments(options: views, value: store.viewAs) { store.setView($0) }.padding(.horizontal, 12).padding(.vertical, 6).accessibilityIdentifier("viewAs") }
            }
            TimelineView(.periodic(from: .now, by: 30)) { t in rows(t.date) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func rows(_ now: Date) -> some View {
        let sorted = store.list.sorted { $0.updatedAt > $1.updatedAt }
        let note = sorted.filter { $0.isCode && $0.isTerminal }, code = sorted.filter { $0.isCode && !$0.isTerminal }
        let chats = sorted.filter { !$0.isCode && ($0.project ?? "") == store.project }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                // Every session is always listed, whatever project is picked.
                if !note.isEmpty { head("Note sessions"); ForEach(note) { SideRow(c: $0, now: now) } }
                if !code.isEmpty { head("Codepad sessions"); ForEach(code) { SideRow(c: $0, now: now) } }
                head(store.project.isEmpty ? Store.general : "Chats in \(store.project)")
                if chats.isEmpty { Text("No chats yet. Send a message to start one.").font(.g(13)).foregroundStyle(C.faint).padding(.horizontal, 10).padding(.vertical, 6) }
                ForEach(chats) { SideRow(c: $0, now: now) }
            }
            .padding(.horizontal, 8).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .refreshable { try? await store.loadList(); await store.refreshStatus() }
    }
    private func head(_ s: String) -> some View {
        Text(s.uppercased()).font(.g(11, 650)).tracking(0.8).foregroundStyle(C.faint).lineLimit(1).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
    }
}

struct Tight: LabelStyle {
    func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 6) { c.icon.font(.system(size: 13, weight: .semibold)); c.title } }
}

struct SideRow: View {
    @Environment(Store.self) private var store
    let c: Summary
    let now: Date
    var body: some View {
        let active = store.chat?.id == c.id, opening = store.opening == c.id
        let mine = store.status?.user?.id
        HStack(spacing: 9) {
            Dot(kind: store.dot(c), size: 7)
            HStack(spacing: 6) {
                if let o = c.owner, let mine, o != mine { tag(store.personName(o), active) }
                if c.isCode, let p = c.project, !p.isEmpty { tag(p, active) }
                Text(c.title ?? "New chat").font(.g(14.5, active ? 550 : 400)).foregroundStyle(C.text).lineLimit(1).contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if active {
                Menu2(items: actions) { Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).foregroundStyle(C.muted).frame(width: 34, height: 30).contentShape(Rectangle()) }
                    .accessibilityLabel("Rename or delete")
            } else { Text((c.queued > 0 ? "\(c.queued) queued · " : "") + ago(c.updatedAt, now: now)).font(.g(11.5)).monospacedDigit().foregroundStyle(C.faint).opacity(opening ? 0 : 1) }
        }
        .padding(.leading, 10).padding(.trailing, active ? 2 : 10).frame(minHeight: 42)
        .background {
            let s = RoundedRectangle(cornerRadius: 11, style: .continuous)
            if active { s.fill(LinearGradient(colors: [C.accent.opacity(0.2), C.accent2.opacity(0.06)], startPoint: .leading, endPoint: .trailing)) } else if opening { s.fill(C.accentSoft) }
        }
        .overlay(alignment: .leading) { if active { Capsule().fill(C.accentLine).frame(width: 3).padding(.vertical, 9).transition(.scale(scale: 0, anchor: .center)) } }
        .overlay(alignment: .trailing) { if opening { Spinner(size: 13).padding(.trailing, 12) } }
        .contentShape(RoundedRectangle(cornerRadius: 11))
        .onTapGesture { Haptic.tap(); if active, store.opening.isEmpty { withAnimation(Move.soft) { store.sideOpen = false } } else { Task { await store.open(c.id) } } }
        .contextMenu { ForEach(actions) { a in Button(role: a.danger ? .destructive : nil, action: a.run) { Label(a.title, systemImage: a.icon) } } }
        .animation(Move.snap, value: active).animation(Move.fade, value: opening)
        .accessibilityElement(children: .combine).accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("chat-" + (c.title ?? "New chat"))
    }
    private var actions: [Action] { [Action(title: "Rename", icon: "pencil") { store.rename(c) }, Action(title: "Delete", icon: "trash", danger: true) { store.delete(c) }] }
    private func tag(_ s: String, _ active: Bool) -> some View {
        Text(s).font(.g(10.5, 600)).foregroundStyle(C.accent).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2).background(active ? C.panel : C.accentSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous)).layoutPriority(1)
    }
}

struct Action: Identifiable { var id: String { title }; let title: String, icon: String; var danger = false; let run: () -> Void }
struct Menu2<L: View>: View {
    let items: [Action]
    @ViewBuilder let label: L
    var body: some View {
        SwiftUI.Menu { ForEach(items) { a in Button(role: a.danger ? .destructive : nil, action: a.run) { Label(a.title, systemImage: a.icon) } } } label: { label }
    }
}
