import SwiftUI

// A question from Codepad, or its finished plan: a card to answer, then what was made of it.
struct CodepadAsk: View {
    @Environment(Store.self) private var store
    let m: Message
    @Bindable var b: Block
    var body: some View {
        if b.state != "pending" { Answered(m: m, b: b).transition(.opacity) } else {
            VStack(alignment: .leading, spacing: 12) {
                if b.name == "ExitPlanMode" { plan } else { questions }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(C.panel.mixed(C.warn, 0.06), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(C.border.mixed(C.warn, 0.5)))
            .shadow(color: C.warn.opacity(0.12), radius: 16, y: 6).padding(.vertical, 10).disabled(b.answering)
            .transition(.scale(scale: 0.95, anchor: .top).combined(with: .opacity))
        }
    }
    private func title(_ t: String, first: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if first { if b.answering { Spinner(size: 12) } else { Dot(kind: "approval") } }
            Text(t).font(.g(15, 600)).foregroundStyle(C.text).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var questions: some View {
        let all = b.questions, ready = !all.isEmpty && all.allSatisfy { !(b.picks[$0.id] ?? []).isEmpty }
        ForEach(all) { q in
            VStack(alignment: .leading, spacing: 8) {
                title(q.text, first: q.id == 0)
                ForEach(Array(q.options.enumerated()), id: \.offset) { _, o in option(o, of: q) }
            }
            .padding(.top, q.id == 0 ? 0 : 6)
        }
        HStack(spacing: 8) {
            Button { store.answer(b, picked: all) } label: { Text("Send answer").frame(maxWidth: .infinity) }.buttonStyle(Primary()).disabled(!ready).accessibilityIdentifier("sendAnswer")
            Button("Skip") { store.answer(b, allow: false) }.buttonStyle(Plain(full: true)).accessibilityIdentifier("skip")
        }
        Text("You can also type your own answer below.").font(.g(12.5)).foregroundStyle(C.muted)
    }
    private func option(_ o: Question.Option, of q: Question) -> some View {
        let on = b.picks[q.id]?.contains(o.label) ?? false
        return Button {
            Haptic.pick()
            withAnimation(Move.snap) {
                if !q.many { b.picks[q.id] = [o.label] } else if on { b.picks[q.id]?.remove(o.label) } else { b.picks[q.id, default: []].insert(o.label) }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 11) {
                Image(systemName: q.many ? (on ? "checkmark.square.fill" : "square") : on ? "largecircle.fill.circle" : "circle").font(.system(size: 16, weight: .medium)).foregroundStyle(on ? C.accent : C.faint).contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(o.name).font(.g(14.5, 550)).foregroundStyle(C.text)
                        if o.tip { Text("Recommended").font(.g(11, 600)).foregroundStyle(C.accent).lineLimit(1).fixedSize().padding(.horizontal, 6).padding(.vertical, 1).background(C.accentSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous)) }
                    }
                    if !o.about.isEmpty { Text(o.about).font(.g(12.5)).foregroundStyle(C.muted) }
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 13).padding(.vertical, 10).frame(minHeight: 44).contentShape(Rectangle())
            .background(on ? C.accentSoft.mixed(C.panel, 0.4) : C.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? C.accent : C.borderStrong))
        }
        .buttonStyle(Press(scale: 0.98)).accessibilityIdentifier("option").accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var plan: some View {
        title("The plan is ready. Go ahead with it?", first: true)
        MarkdownBody(model: b.body, text: b.plan).padding(.horizontal, 13).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(C.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(C.border))
        VStack(spacing: 8) {
            Button { store.answer(b, allow: true, more: ["mode": "default"]) } label: { Text("Approve").frame(maxWidth: .infinity) }.buttonStyle(Primary()).accessibilityHint("It asks before each file change and command").accessibilityIdentifier("approve")
            Button("Approve and allow file changes") { store.answer(b, allow: true, more: ["mode": "acceptEdits"]) }.buttonStyle(Plain(full: true)).accessibilityIdentifier("approveEdits")
            Button("Ask for changes") { Haptic.tap(); store.focusInput += 1 }.buttonStyle(Plain(full: true)).accessibilityIdentifier("changePlan")
        }
    }
}

private struct Answered: View {
    @Environment(Store.self) private var store
    let m: Message
    @Bindable var b: Block
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if b.name == "ExitPlanMode" {
                Button { Haptic.tap(); withAnimation(Move.soft) { b.open.toggle() }; if b.open, b.later { Task { await store.fill(m) } } } label: {
                    HStack(spacing: 8) {
                        Text(outcome).font(.g(14, 600)).foregroundStyle(C.text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(C.muted.opacity(0.6)).rotationEffect(.degrees(b.open ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("planDone")
                if b.open { if b.later { Text("Loading…").font(.g(13)).foregroundStyle(C.muted) } else { MarkdownBody(model: b.body, text: b.plan).transition(.opacity) } }
            } else {
                ForEach(b.questions) { q in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(q.text).font(.g(12.5)).foregroundStyle(C.muted)
                        if let a = b.answers[q.text] ?? (b.said.isEmpty ? [ "denied": "Skipped", "expired": "Not answered" ][b.state] : nil) { Text(a).font(.g(14, 600)).foregroundStyle(C.text) }
                    }
                }
                if !b.said.isEmpty { Text(b.said).font(.g(14, 600)).foregroundStyle(C.text) }
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
        .background(C.panel, in: RoundedRectangle(cornerRadius: 13, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(C.border)).padding(.vertical, 8)
        .accessibilityElement(children: .contain).accessibilityIdentifier("answered")
    }
    private var outcome: String {
        if b.state == "allowed" { return "Plan approved" + (b.how == "acceptEdits" ? ", file changes allowed" : "") }
        if !b.said.isEmpty { return "Changes to the plan: " + b.said }
        return b.state == "denied" ? "Plan not approved" : "Plan, not answered"
    }
}

// The checklist Codepad keeps while it works. It stands where it last changed, so it moves along with
// the work, and folds once everything on it is done.
struct Checklist: View {
    @Environment(Store.self) private var store
    let m: Message
    var body: some View {
        let live = store.isStreaming(m), done = m.checklist.filter { $0.state == "completed" }.count, all = done == m.checklist.count, open = m.listOpen ?? (live || !all)
        VStack(alignment: .leading, spacing: 0) {
            Button { Haptic.tap(); withAnimation(Move.soft) { m.listOpen = !open } } label: {
                HStack(spacing: 10) {
                    Text("Checklist").font(.g(14, 600)).foregroundStyle(C.text)
                    Text("\(done) of \(m.checklist.count) done").font(.g(12.5, 500)).foregroundStyle(C.muted).monospacedDigit().contentTransition(.numericText())
                    Spacer(minLength: 4)
                    Capsule().fill(C.chip).frame(width: 84, height: 5)
                        .overlay(alignment: .leading) { Capsule().fill(all ? AnyShapeStyle(C.ok) : AnyShapeStyle(C.name)).frame(width: 84 * CGFloat(done) / CGFloat(max(1, m.checklist.count))) }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(C.muted.opacity(0.6)).rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.horizontal, 14).frame(minHeight: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityIdentifier("checklist")
            if open {
                VStack(alignment: .leading, spacing: 8) { ForEach(m.checklist) { t in line(t, live) } }
                    .padding(.horizontal, 14).padding(.bottom, 13).frame(maxWidth: .infinity, alignment: .leading).transition(.opacity)
            }
        }
        .background(C.panel, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(C.border)).padding(.vertical, 8)
    }
    private func line(_ t: Todo, _ live: Bool) -> some View {
        let done = t.state == "completed", now = t.state == "in_progress"
        return HStack(alignment: .firstTextBaseline, spacing: 11) {
            ZStack {
                if done { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(C.ok).transition(.scale.combined(with: .opacity)) }
                else if now, live { Spinner(size: 14, width: 2) }
                else { Circle().strokeBorder(now ? C.accent : C.borderStrong, lineWidth: now ? 2 : 1.5).frame(width: 15, height: 15) }
            }
            .frame(width: 16, height: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text(t.text).font(.g(14, now ? 600 : 400)).foregroundStyle(done ? C.faint : now ? C.text : C.muted).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("\(t.text), \(done ? "done" : now ? "in progress" : "to do")").accessibilityIdentifier("todo")
    }
}
