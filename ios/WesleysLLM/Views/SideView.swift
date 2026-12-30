import SwiftUI

struct SideView: View {
    @Environment(Store.self) private var store
    let wide: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { Haptic.tap(); store.newChat(); store.focusInput += 1 } label: { Label("New chat", systemImage: "plus").frame(maxWidth: .infinity) }
                    .buttonStyle(Primary()).accessibilityIdentifier("newChat")
                if store.access != "off" {
                    Button { Haptic.tap(); store.newSession() } label: { Label("Codepad", systemImage: "terminal").frame(maxWidth: .infinity) }
                        .buttonStyle(Plain()).accessibilityIdentifier("newCodepad")
                }
            }
            .labelStyle(Tight())
            .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
            if let u = store.status?.user {
                HStack(spacing: 8) {
                    Face(letter: u.name.prefix(1).uppercased())
                    (Text("Signed in as ") + Text(u.name).font(.g(12.5, 600)).foregroundColor(C.text)).font(.g(12.5)).foregroundStyle(C.muted).lineLimit(1)
                    Spacer()
                    if u.guest {
                        Button { Haptic.firm(); store.signOut() } label: { Text("Sign out").font(.g(12.5, 550)).foregroundStyle(C.muted).padding(.horizontal, 8).frame(minHeight: 34).contentShape(Rectangle()) }
                            .buttonStyle(Press()).accessibilityIdentifier("signOut")
                    }
                }
                .padding(.leading, 14).padding(.trailing, u.guest ? 6 : 14).padding(.vertical, u.guest ? 0 : 4)
                let views = store.viewOptions
                if views.count > 3 {
                    Dropdown(choices: views.map { Choice(id: $0.id, title: $0.label) }, value: store.viewAs, name: "Whose chats") { store.setView($0) }.padding(.horizontal, 12).padding(.vertical, 6)
                } else if views.count > 1 { Segments(options: views, value: store.viewAs) { store.setView($0) }.padding(.horizontal, 12).padding(.vertical, 6).accessibilityIdentifier("viewAs") }
            }
            TimelineView(.periodic(from: .now, by: 30)) { t in rows(t.date) }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @State private var whole: Set<String> = [] // people whose whole list is shown

    private func rows(_ now: Date) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if store.viewAs == "all" { everyone(now) } else { sections(now) }
            }
            .padding(.horizontal, 8).padding(.bottom, 20)
        }
        .scrollIndicators(.hidden)
        .refreshable { try? await store.loadList(); await store.refreshStatus() }
    }
    @ViewBuilder private func sections(_ now: Date) -> some View {
        let sorted = store.list.sorted { $0.updatedAt > $1.updatedAt }, theirs = !store.viewAs.isEmpty
        let note = sorted.filter { $0.isCode && $0.isTerminal }, code = sorted.filter { $0.isCode && !$0.isTerminal }
        // Someone else's chats are all listed: their projects aren't the one picked here.
        let chats = sorted.filter { !$0.isCode && (theirs || ($0.project ?? "") == store.project) }
        // Every session is always listed, whatever project is picked.
        if !note.isEmpty { head("Note sessions"); ForEach(note) { SideRow(c: $0, now: now) } }
        if !code.isEmpty { head("Codepad sessions"); ForEach(code) { SideRow(c: $0, now: now) } }
        head(theirs ? "Chats" : store.project.isEmpty ? Store.general : "Chats in \(store.project)")
        if chats.isEmpty { none(theirs ? "No chats yet." : "No chats yet. Send a message to start one.") }
        ForEach(chats) { SideRow(c: $0, now: now) }
    }
    @ViewBuilder private func everyone(_ now: Date) -> some View {
        let people = store.byPerson(whole: whole)
        if people.isEmpty { none("No chats yet.") }
        ForEach(people) { p in
            HStack(spacing: 8) {
                Face(letter: p.face)
                Text(p.name).font(.g(13.5, 600)).foregroundStyle(C.text).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(p.all.count)").font(.g(11.5, 500)).monospacedDigit().foregroundStyle(C.faint).contentTransition(.numericText())
            }
            .padding(.leading, 6).padding(.trailing, 10).padding(.top, 14).padding(.bottom, 5)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader).accessibilityIdentifier("person-" + p.name)
            ForEach(p.shown) { SideRow(c: $0, now: now) }
            if (p.open && p.all.count > Store.few) || p.shown.count < p.all.count {
                Button { Haptic.tap(); withAnimation(Move.soft) { if whole.remove(p.id) == nil { whole.insert(p.id) } } } label: {
                    Text(p.open ? "Show fewer" : "Show \(p.all.count - p.shown.count) more").font(.g(12.5, 550)).foregroundStyle(C.muted).padding(.leading, 26).padding(.trailing, 12).frame(minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(Press()).accessibilityIdentifier("more-" + p.name)
            }
        }
    }
    private func none(_ s: String) -> some View { Text(s).font(.g(13)).foregroundStyle(C.faint).padding(.horizontal, 10).padding(.vertical, 6) }
    private func head(_ s: String) -> some View {
        Text(s.uppercased()).font(.g(11, 650)).tracking(0.8).foregroundStyle(C.faint).lineLimit(1).padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
    }
}

// Someone's first letter.
struct Face: View {
    let letter: String
    var body: some View { Text(letter).font(.g(11, 650)).foregroundStyle(.white).frame(width: 22, height: 22).background(C.fill, in: Circle()).accessibilityHidden(true) }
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
        // Someone else's chat in a project says so too, and among everyone's a session is marked ">_".
        let mark = [store.viewAs == "all" && c.isCode ? ">_" : "", c.isCode || !store.viewAs.isEmpty ? c.project ?? "" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        HStack(spacing: 9) {
            Dot(kind: store.dot(c), size: 7)
            HStack(spacing: 6) {
                if !mark.isEmpty { tag(mark, active) }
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
        .accessibilityValue(["approval": "Waiting for you", "running": "Writing", "queued": "Waiting for the model", "unseen": "New reply", "error": "Ended with an error"][store.dot(c)] ?? "")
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
