import SwiftUI

// The bar at the start of a session: where it runs, its approvals and its model.
struct SessionBar: View {
    @Environment(Store.self) private var store
    @Binding var frames: [Menu: CGRect]
    var body: some View {
        if let chat = store.chat {
            let h = store.host(chat.host), note = chat.isTerminal
            VStack(alignment: .leading, spacing: 9) {
                (Text(note ? "Note on " : "Codepad on ") + Text(h?.name ?? chat.hostName ?? chat.host ?? "").font(.g(12.5, 650)).foregroundColor(C.text) + Text(" in ") + Text(chat.cwd).font(.m(12)).foregroundColor(C.text) + Text(note ? " · running in a terminal there" : ""))
                    .font(.g(12.5)).foregroundStyle(C.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                Flow(spacing: 8) {
                    pick(.mode, Mode.label[chat.mode] ?? chat.mode, "Permission mode")
                    if !note {
                        let def = store.status?.defaultModel ?? ""
                        pick(.sessionModel, chat.pendingModel != nil ? "Switching…" : chat.model ?? (def.isEmpty ? "Default model" : "Default (\(def))"), "Model").disabled(chat.pendingModel != nil)
                    }
                }
                if h?.online != true {
                    Text(note ? "Closed: the terminal running this session has quit. Start note there to begin a new one." : "Offline: start its Codepad host to continue (see the README).").font(.g(12.5, 600)).foregroundStyle(C.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 13).padding(.vertical, 11)
            .background(C.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(C.border))
        }
    }
    private func pick(_ m: Menu, _ label: String, _ what: String) -> some View {
        Button { Haptic.tap(); UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil); withAnimation(Move.pop) { store.menu = store.menu == m ? nil : m } } label: {
            HStack(spacing: 6) {
                Text(label).font(.g(12.5, 500)).foregroundStyle(C.text).lineLimit(1).contentTransition(.opacity)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(C.muted).rotationEffect(.degrees(store.menu == m ? 180 : 0))
            }
            .padding(.horizontal, 11).frame(minHeight: 34).background(C.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(store.menu == m ? C.borderStrong.mixed(C.accent, 0.4) : C.borderStrong))
        }
        .buttonStyle(Press()).modifier(Anchor(menu: m, frames: $frames)).accessibilityLabel("\(what): \(label)").accessibilityIdentifier(m == .mode ? "mode" : "sessionModel")
    }
}

// One part of a Codepad reply. Steps form a timeline, joined by a line.
struct StepRow: View {
    @Environment(Store.self) private var store
    let m: Message
    @Bindable var b: Block
    let joined: Bool
    var body: some View {
        switch b.kind {
        case .text:
            let live = store.isStreaming(m) && m.blocks?.last?.id == b.id
            MarkdownBody(model: b.body, text: live ? b.text : b.text.trimmed, live: live).padding(.vertical, 8).contextMenu { if !live { TextActions(text: b.text.trimmed) } }
        case .tool: tool
        case .permission: PermissionCard(b: b)
        case .thinking: EmptyView()
        }
    }
    private var tool: some View {
        let asking = m.blocks?.contains { $0.kind == .permission && $0.state == "pending" } ?? false
        let live = b.ok == nil && store.isStreaming(m) && !asking
        let color = b.ok == true ? C.ok : b.ok == false ? C.bad : live ? C.accent : C.muted
        return HStack(alignment: .top, spacing: 8) {
            ZStack {
                Circle().fill(C.panel)
                Circle().strokeBorder(b.ok == nil ? C.borderStrong : C.border.mixed(color, 0.5), lineWidth: live ? 2 : 1)
                if live { Spinner(size: 23, width: 2, color: AnyShapeStyle(AngularGradient(colors: [C.accent, C.accent2], center: .center))) }
                Image(systemName: b.icon).font(.system(size: 10.5, weight: .bold)).foregroundStyle(color).symbolEffect(.bounce, value: b.ok)
            }
            .frame(width: 25, height: 25).padding(.top, 5)
            VStack(alignment: .leading, spacing: 0) {
                Button { Haptic.tap(); withAnimation(Move.soft) { b.open.toggle() } } label: {
                    HStack(spacing: 8) {
                        Text(verbatim: b.line).font(.m(12.5)).foregroundStyle(live ? C.text : C.muted).lineLimit(b.open ? 6 : 1).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(C.muted.opacity(0.6)).rotationEffect(.degrees(b.open ? 180 : 0))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 35).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("step")
                if b.open {
                    Output(text: b.result.map { $0.isEmpty ? "(no output)" : $0 } ?? "(running…)").padding(.leading, 8).padding(.bottom, 9).transition(.opacity)
                }
            }
        }
        .background(alignment: .topLeading) { if joined { Rectangle().fill(C.borderStrong).frame(width: 1).padding(.leading, 12).padding(.top, 30).padding(.bottom, -5) } }
        .contextMenu { TextActions(text: b.line + (b.result.map { "\n\n" + $0 } ?? "")) }
    }
}

struct Output: View {
    let text: String
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { ForEach(Array(parts.enumerated()), id: \.offset) { _, p in Text(verbatim: p).font(.m(12)).foregroundStyle(C.text).lineSpacing(3) } }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10)
        }
        .frame(maxHeight: 260).fixedSize(horizontal: false, vertical: true)
        .background(C.codeBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(C.border))
    }
    // Long output in pieces of 80 lines, so only what's visible is laid out.
    private var parts: [String] {
        let l = text.split(separator: "\n", omittingEmptySubsequences: false)
        return stride(from: 0, to: l.count, by: 80).map { l[$0..<min($0 + 80, l.count)].joined(separator: "\n") }
    }
}

struct PermissionCard: View {
    @Environment(Store.self) private var store
    let b: Block
    var body: some View {
        if b.state == "pending" {
            let what = store.alwaysWhat(b)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    if b.answering { Spinner(size: 12) } else { Dot(kind: "approval") }
                    Text(b.question).font(.g(15, 600)).foregroundStyle(C.text)
                }
                Output(text: b.detail)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Button { store.answer(b, allow: true, always: false) } label: { Text("Allow").frame(maxWidth: .infinity) }.buttonStyle(Primary()).accessibilityIdentifier("allow")
                        Button("Deny") { store.answer(b, allow: false, always: false) }.buttonStyle(Plain(full: true)).accessibilityIdentifier("deny")
                    }
                    Button(what.map { "Allow \($0) this session" } ?? "Allow for this session") { store.answer(b, allow: true, always: true) }.buttonStyle(Plain(full: true)).accessibilityIdentifier("always")
                }
                .disabled(b.answering)
            }
            .padding(14).background(C.panel.mixed(C.warn, 0.06), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(C.border.mixed(C.warn, 0.5)))
            .shadow(color: C.warn.opacity(0.12), radius: 16, y: 6).padding(.vertical, 10)
            .transition(.scale(scale: 0.95, anchor: .top).combined(with: .opacity))
        } else {
            // The card folds into its one-line answer.
            Text(verbatim: "\(done): \(b.line)").font(.g(12.5)).foregroundStyle(C.faint).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 41).padding(.vertical, 5)
                .contextMenu { TextActions(text: b.line) }.transition(.opacity)
        }
    }
    private var done: String {
        switch b.state {
        case "allowed": b.always ? (store.alwaysWhat(b).map { "Allowed, with \($0) this session" } ?? "Allowed for this session") : "Allowed"
        case "denied": "Denied"
        case "expired": "Not answered"
        default: b.state
        }
    }
}

struct ReplyEnd: View {
    @Environment(Store.self) private var store
    let m: Message
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !m.error.isEmpty { Text(m.error).font(.g(14)).foregroundStyle(C.bad).padding(.top, 8) }
            Foot(m: m, text: done, parts: thoughts, live: store.isStreaming(m))
        }
        .frame(maxWidth: .infinity, minHeight: 1, alignment: .leading)
    }
    private var done: String {
        guard let r = m.result else { return "" }
        return ["\(r.stopped ? "Stopped" : r.isError ? "Ended with an error" : "Done") · \(r.turns) step\(r.turns == 1 ? "" : "s") · \(Int((r.durationMs / 1000).rounded())) s", statsText(r.stats, prompt: false)].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    // The thinking, each part with the step that came after it.
    private var thoughts: [Thought] {
        let blocks = m.blocks ?? []
        return blocks.enumerated().compactMap { i, b in
            guard b.kind == .thinking, !b.text.trimmed.isEmpty else { return nil }
            guard m.thoughtsOpen else { return Thought(text: "", then: "") } // only counted while closed
            let next = blocks[(i + 1)...].first { $0.kind != .permission }
            let then = next == nil || next!.kind == .thinking ? "" : next!.kind == .tool ? String(next!.line.prefix(200)) : "wrote: " + String(next!.text.trimmed.prefix(300).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).prefix(120))
            return Thought(text: b.text, then: then)
        }
    }
}
