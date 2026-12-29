import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct Composer: View {
    @Environment(Store.self) private var store
    let wide: Bool
    let low: CGFloat
    @Binding var frames: [Menu: CGRect]
    @State private var focused = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickPhotos = false
    @State private var pickFiles = false
    @State private var camera = false
    @State private var tip = false
    @Namespace private var spot
    @Environment(\.horizontalSizeClass) private var size

    var body: some View {
        @Bindable var store = store
        let live = store.liveText, phase = store.phase
        VStack(spacing: 0) {
            if !store.commandHits.isEmpty, focused || store.showAllCommands { Commands().padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity)) }
            if !live.isEmpty {
                HStack(spacing: 7) {
                    Orb(size: 28, phase: phase).padding(.leading, -5)
                    Text(live).font(.g(12.5, phase == .wait ? 550 : 400)).monospacedDigit().foregroundStyle(phase == .wait ? C.warn : C.muted).lineLimit(1).minimumScaleFactor(0.8).contentTransition(.numericText())
                        .animation(.snappy(duration: 0.25), value: live)
                    Spacer(minLength: 0)
                }
                .frame(height: 24).padding(.horizontal, 6).padding(.bottom, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityIdentifier("live")
            }
            if !store.pending.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(store.pending) { p in
                            Thumb(image: p.thumb, name: p.error ?? p.name, file: p.kind == "file", badge: p.badge, bad: p.error != nil)
                                .overlay { if p.loading { Spinner(size: 20, width: 2.5) } }
                                .overlay(alignment: .topTrailing) {
                                    Button { Haptic.tap(); store.remove(p) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(C.text).frame(width: 24, height: 24).background(C.panel, in: Circle()).overlay(Circle().strokeBorder(C.borderStrong)).padding(8).contentShape(Rectangle()) }
                                        .buttonStyle(Press()).offset(x: 15, y: -15).accessibilityLabel("Remove \(p.name)")
                                }
                                .transition(.scale(scale: 0.7).combined(with: .opacity))
                        }
                    }
                    .padding(.top, 9).padding(.horizontal, 4).padding(.trailing, 8)
                }
                .scrollIndicators(.hidden).scrollClipDisabled().padding(.bottom, 10).transition(.opacity)
            }
            if let why = store.saying {
                HStack(spacing: 8) {
                    Text(why).font(.g(13.5)).foregroundStyle(C.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    Button { Haptic.tap(); store.tell(nil) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(C.muted).frame(width: 36, height: 36).contentShape(Rectangle()) }
                        .buttonStyle(Press()).accessibilityLabel("Close")
                }
                .padding(.leading, 14).padding(.trailing, 4).padding(.vertical, 4)
                .background(C.panel.mixed(store.sayingGood ? C.accent : C.bad, 0.1), in: RoundedRectangle(cornerRadius: 15, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(C.border.mixed(store.sayingGood ? C.accent : C.bad, 0.35)))
                .padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityElement(children: .contain).accessibilityIdentifier("notice")
            }
            if store.chat?.queue.isEmpty == false { QueueList().padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity)) }
            // The box shows a remark in place of its hint; with text in it, it goes above.
            if let notice = store.placeholder, !store.input.isEmpty {
                Text(notice).font(.g(12.5)).foregroundStyle(C.muted).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.bottom, 7)
                    .transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityIdentifier("remark")
            }
            box(phase)
            meta.padding(.top, 8).padding(.leading, 2).padding(.trailing, wide ? 2 : -4).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { let t = !wide && $0 < 560; if store.tightRow != t { store.tightRow = t } }
        }
        .frame(maxWidth: 800).padding(.horizontal, 10).padding(.top, 4).padding(.bottom, low).frame(maxWidth: .infinity)
        .animation(Move.soft, value: live.isEmpty).animation(Move.snap, value: store.commandHits).animation(Move.snap, value: store.pending.count)
        .photosPicker(isPresented: $pickPhotos, selection: $photos, maxSelectionCount: Media.maxImages, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, items in guard !items.isEmpty else { return }; photos = []; Task { await take(items) } }
        .fileImporter(isPresented: $pickFiles, allowedContentTypes: store.isCode ? [.item] : [.image, .movie], allowsMultipleSelection: true) { r in if case .success(let urls) = r { urls.forEach(store.add(file:)) } }
        .fullScreenCover(isPresented: $camera) { Camera { d in if let d { store.add(image: d, name: "photo.jpg") } }.ignoresSafeArea() }
        .onChange(of: store.focusInput) { focused = true }
        .onChange(of: focused) { _, f in if !f { withAnimation(Move.fade) { store.showAllCommands = false } } }
        .dropDestination(for: Data.self) { d, _ in guard store.canAttach else { return false }; d.forEach { store.add(image: $0, name: "image") }; return true }
    }

    private var hint: String {
        store.placeholder ?? store.openAsk.map { $0.name == "ExitPlanMode" ? "Say what to change in the plan…" : "Type your answer…" } ?? (store.isCode ? "Tell \(store.inTerminal ? "Note" : "Codepad") what to do…" : "Message your local model…")
    }

    private func box(_ phase: Phase) -> some View {
        // Writing during a reply, on a phone: the text gets the whole width, the buttons a row of their own.
        let two = store.canQueue && size != .regular
        return VStack(spacing: 2) {
            HStack(alignment: .bottom, spacing: 2) {
                if !two { attach }
                ZStack(alignment: .topLeading) {
                    if store.input.isEmpty { Text(hint).font(.g(16)).foregroundStyle(C.faint).lineLimit(store.placeholder == nil ? 1 : 4).minimumScaleFactor(0.85).padding(.horizontal, 4).padding(.vertical, 9).allowsHitTesting(false).id(hint).transition(.opacity).accessibilityHidden(true) }
                    InputText(store: store, text: store.input, focused: $focused, canPaste: store.canAttach) { store.send() } paste: { store.add(image: $0, name: "pasted image") }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, two ? 8 : 0)
                if !two { buttons(words: false) }
            }
            if two { HStack(spacing: 2) { attach; Spacer(minLength: 0); buttons(words: true) }.transition(.opacity) }
        }
        .padding(6)
        .background(C.panel, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(focused ? C.borderStrong.mixed(C.accent, 0.5) : C.borderStrong))
        .overlay(WorkRing(phase: phase, radius: 26))
        .background(WorkRing(phase: phase, radius: 26, glow: true))
        .background(RoundedRectangle(cornerRadius: 29, style: .continuous).fill(C.accent.opacity(focused && phase == .idle ? 0.16 : 0)).padding(-3))
        .shadow(color: C.shadow.opacity(0.6), radius: 16, y: 8)
        .animation(Move.snap, value: store.showAside).animation(Move.snap, value: store.canQueue).animation(Move.fade, value: focused)
    }
    private var attach: some View {
            SwiftUI.Menu {
                Button("Photo library", systemImage: "photo.on.rectangle") { pickPhotos = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) { Button("Take a photo", systemImage: "camera") { camera = true } }
                Button("Choose files", systemImage: "folder") { pickFiles = true }
            } label: { Image(systemName: "paperclip").font(.system(size: 18, weight: .medium)).foregroundStyle(C.muted).frame(width: 40, height: 40).contentShape(Rectangle()) }
                .disabled(!store.canAttach).opacity(store.canAttach ? 1 : 0.4)
                .accessibilityLabel(store.canAttach ? (store.isCode ? "Attach files or images" : "Attach images or a video") : "The selected model can't see images").accessibilityIdentifier("attach")
                .matchedGeometryEffect(id: "attach", in: spot)
    }
    // Ask aside, and Send while a reply runs (it waits its turn then); the last one is Send, or Stop.
    @ViewBuilder private func buttons(words: Bool) -> some View {
        if store.showAside {
            Button { Haptic.firm(); Task { await store.askTyped() } } label: {
                HStack(spacing: 7) {
                    if store.asking { Spinner(size: 15) } else { Image(systemName: "arrow.turn.down.right").font(.system(size: 14, weight: .bold)) }
                    if words { Text("Ask aside").font(.g(14, 550)) }
                }
                .foregroundStyle(C.accent).padding(.horizontal, words ? 14 : 0).frame(minWidth: 40, minHeight: 40).background(C.accentSoft, in: Capsule())
            }
            .buttonStyle(Press()).accessibilityLabel("Ask as a side question").accessibilityIdentifier("aside")
            .transition(.scale(scale: 0.3).combined(with: .opacity)).padding(.trailing, 6)
        }
        if store.canQueue {
            Button { store.send() } label: {
                ZStack {
                    Circle().fill(C.fill)
                    if store.sending { Spinner(size: 18, width: 2.4, color: AnyShapeStyle(.white)) } else { Image(systemName: "arrow.up").font(.system(size: 17, weight: .bold)).foregroundStyle(.white) }
                }
                .frame(width: 40, height: 40).shadow(color: C.accent.opacity(0.45), radius: 9, y: 4)
            }
            .buttonStyle(Press(scale: 0.88)).disabled(store.sending).accessibilityLabel("Send when this reply is done").accessibilityIdentifier("queue")
            .transition(.scale(scale: 0.3).combined(with: .opacity)).padding(.trailing, 6)
        }
        send.matchedGeometryEffect(id: "send", in: spot)
    }

    private var send: some View {
        let stop = store.running, busy = store.sending && !stop
        let on = stop || busy || !store.input.trimmed.isEmpty || !store.pending.isEmpty
        return Button { stop ? store.stop() : store.send() } label: {
            ZStack {
                Circle().fill(stop ? AnyShapeStyle(C.panel) : AnyShapeStyle(C.fill))
                if stop { Circle().strokeBorder(C.borderStrong) }
                if busy { Spinner(size: 18, width: 2.4, color: AnyShapeStyle(.white)) } else {
                    Image(systemName: stop ? "stop.fill" : "arrow.up").font(.system(size: stop ? 15 : 17, weight: .bold)).foregroundStyle(stop ? AnyShapeStyle(C.bad) : AnyShapeStyle(.white)).contentTransition(.symbolEffect(.replace.downUp))
                }
            }
            .frame(width: 40, height: 40).shadow(color: C.accent.opacity(stop || !on ? 0 : 0.45), radius: 9, y: 4)
        }
        .buttonStyle(Press(scale: 0.88)).disabled(busy).opacity(on ? 1 : 0.55)
        .animation(Move.pop, value: stop).animation(Move.snap, value: on).animation(Move.snap, value: busy)
        .accessibilityLabel(stop ? "Stop" : "Send").accessibilityIdentifier("send")
    }

    private var meta: some View {
        @Bindable var store = store
        let roomy = !store.tightRow // everything with its name; else the notes checkbox is in the notes (NotesSheet)
        return HStack(spacing: wide ? 8 : 6) {
            if let (u, ctx, level) = store.meter {
                let compacting = store.chat?.runKind == "compact" && store.running
                Button { tip = true } label: {
                    HStack(spacing: 7) {
                        Capsule().fill(C.chip).overlay(Capsule().strokeBorder(C.border)).frame(width: 40, height: 6)
                            .overlay(alignment: .leading) { Capsule().fill(level == "full" ? AnyShapeStyle(C.bad) : level == "warn" ? AnyShapeStyle(C.warn) : AnyShapeStyle(LinearGradient(colors: [C.accent3, C.accent, C.accent2], startPoint: .leading, endPoint: .trailing))).frame(width: max(u.used > 0 ? 3 : 0, 40 * min(1, u.used / ctx)), height: 6) }
                            .modifier(Pulse(on: compacting))
                        Text("\(u.approx ? "~" : "")\(kTok(u.used)) / \(kTok(ctx))").monospacedDigit().contentTransition(.numericText(value: u.used)).lineLimit(1)
                    }
                    .animation(.spring(response: 0.5, dampingFraction: 0.9), value: u.used).frame(minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain).popover(isPresented: $tip) { Tip(text: store.meterDetail) }.accessibilityLabel(store.meterDetail).accessibilityIdentifier("meter").layoutPriority(2)
            }
            if !store.isCode {
                Button { Haptic.tap(); store.openCompact() } label: {
                    if roomy { Text("Compact").font(.g(12, 500)).padding(.horizontal, 11).frame(minHeight: 26).overlay(Capsule().strokeBorder(C.border)).contentShape(Rectangle()) } else { Image(systemName: "rectangle.compress.vertical").font(.system(size: 14, weight: .medium)).frame(width: 34, height: 38).contentShape(Rectangle()) }
                }
                    .buttonStyle(Press()).accessibilityLabel("Compact").disabled(store.running || store.chat == nil || store.sendable.live.isEmpty).opacity(store.running || store.chat == nil || store.sendable.live.isEmpty ? 0.5 : 1).accessibilityIdentifier("compact")
                    .layoutPriority(2).transaction(value: store.meter?.0.used) { $0.animation = nil } // out of the way of a longer number at once
            }
            Spacer(minLength: 0)
            if !store.isCode, roomy {
                Button { Haptic.pick(); withAnimation(Move.pop) { store.allowEdits.toggle() } } label: { HStack(spacing: 7) { Check(on: store.allowEdits); Text("Edit notes") }.frame(minHeight: 30).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(store.status?.allowModelEdits == false).opacity(store.status?.allowModelEdits == false ? 0.5 : 1)
                    .accessibilityLabel("Model can edit project notes").accessibilityValue(store.allowEdits ? "On" : "Off").accessibilityIdentifier("allowEdits")
            }
            if !wide { HStack(spacing: 0) { ModelButton(frames: $frames, tight: true); NotesButton() }.layoutPriority(1) } // a long name gives way, not the rest
        }
        .font(.g(12.5)).foregroundStyle(C.muted).frame(minHeight: wide ? 30 : 40)
    }

    private func take(_ items: [PhotosPickerItem]) async {
        for i in items {
            if i.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                if let v = try? await i.loadTransferable(type: Clip.self) { store.add(video: v.url, name: "video") } else { store.flash("Could not read this video.") }
            } else if let d = try? await i.loadTransferable(type: Data.self) { store.add(image: d, name: "photo") } else { store.flash("Could not read this photo.") }
        }
    }
}

// The messages that wait, above the message box.
struct QueueList: View {
    @Environment(Store.self) private var store
    @State private var busy = false
    var body: some View {
        let list = store.chat?.queue ?? [], held = !store.running && list.first?.now != true
        VStack(alignment: .leading, spacing: 0) {
            Text(held ? "Not sent, because the reply before didn't finish" : list.count > 1 ? "\(list.count) messages, sent one after the other" : store.chat?.runKind == "compact" ? "Sent when compacting is done" : "Sent when this reply is done")
                .font(.g(12)).foregroundStyle(held ? C.warn : C.muted).padding(.horizontal, 11).padding(.top, 6).padding(.bottom, 1).accessibilityIdentifier("queueHead")
            if list.count > 4 { ScrollView { rows(list) }.frame(height: 196) } else { rows(list) }
        }
        .padding(4).frame(maxWidth: .infinity, alignment: .leading)
        .background(C.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(C.borderStrong)).shadow(color: C.shadow.opacity(0.5), radius: 14, y: 6)
    }
    private func rows(_ list: [Queued]) -> some View {
        VStack(spacing: 0) {
            ForEach(list) { q in
                row(q).overlay(alignment: .top) { if q.id != list.first?.id { Rectangle().fill(C.border).frame(height: 1).padding(.horizontal, 10) } }
                    .transition(.opacity.combined(with: .offset(y: 8)))
            }
        }
    }
    private func row(_ q: Queued) -> some View {
        let pictures = q.attachments.compactMap(\.thumb).prefix(3), names = q.attachments.filter { $0.thumb == nil }.map(\.name)
        return HStack(spacing: 0) {
            ForEach(Array(pictures.enumerated()), id: \.offset) { _, p in Image(uiImage: p).resizable().scaledToFill().frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).padding(.trailing, 6) }
            VStack(alignment: .leading, spacing: 1) {
                if !q.content.isEmpty { Text(verbatim: q.content).font(.g(14)).foregroundStyle(C.text).lineLimit(2) }
                if !names.isEmpty { Text(names.joined(separator: ", ")).font(.g(12)).foregroundStyle(C.muted).lineLimit(1) }
                if !q.error.isEmpty { Text(q.error).font(.g(12)).foregroundStyle(C.bad).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { act { await store.sendNow(q) } } label: { Text(q.now ? "Sending…" : "Send now").font(.g(13.5, 600)).foregroundStyle(C.accent).lineLimit(1).fixedSize().padding(.horizontal, 8).frame(minHeight: 42).contentShape(Rectangle()) }
                .buttonStyle(Press()).accessibilityHint("Stops the reply in progress and sends this right away").accessibilityIdentifier("sendNow")
            icon("pencil", "Edit", "editQueued") { await store.edit(q) }
            icon("xmark", "Remove", "removeQueued") { await store.remove(q) }
        }
        .padding(.leading, 11).padding(.vertical, 1).disabled(busy || q.now).opacity(q.now ? 0.6 : 1)
    }
    private func icon(_ name: String, _ label: String, _ id: String, _ go: @escaping () async -> Void) -> some View {
        Button { act(go) } label: { Image(systemName: name).font(.system(size: 13, weight: .semibold)).foregroundStyle(C.muted).frame(width: 36, height: 42).contentShape(Rectangle()) }
            .buttonStyle(Press()).accessibilityLabel(label).accessibilityIdentifier(id)
    }
    private func act(_ go: @escaping () async -> Void) { Haptic.firm(); busy = true; Task { await go(); busy = false } }
}

struct Clip: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { r in
            let to = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + r.file.pathExtension)
            try FileManager.default.copyItem(at: r.file, to: to)
            return Clip(url: to)
        }
    }
}

// The tick draws itself from left to right.
struct Check: View {
    let on: Bool
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? AnyShapeStyle(C.fill) : AnyShapeStyle(C.panel))
            if !on { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(C.borderStrong, lineWidth: 1.5) }
            Tick().trim(from: 0, to: on ? 1 : 0).stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)).padding(4.5)
        }
        .frame(width: 18, height: 18)
    }
    struct Tick: Shape { func path(in r: CGRect) -> Path { Path { p in p.move(to: CGPoint(x: r.minX, y: r.midY + 0.5)); p.addLine(to: CGPoint(x: r.minX + r.width * 0.37, y: r.maxY - 0.8)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + 1)) } } }
}

// The commands typed with "/".
struct Commands: View {
    @Environment(Store.self) private var store
    var body: some View {
        VStack(spacing: 0) {
            ForEach(store.commandHits) { c in
                Button { Haptic.pick(); store.pick(command: c) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("/" + c.name + (c.args.isEmpty ? "" : " " + c.args)).font(.m(13.5, 600)).foregroundStyle(C.accent)
                        Text(c.help).font(.g(12.5)).foregroundStyle(C.muted).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
                }
                .buttonStyle(Press(scale: 0.98)).transition(.opacity)
            }
        }
        .padding(5).background(C.panel, in: RoundedRectangle(cornerRadius: 17, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(C.borderStrong)).shadow(color: C.shadow, radius: 24, y: 10)
        .accessibilityIdentifier("commands")
    }
}

// The message box: grows with its text, takes pasted pictures, and with a keyboard attached sends
// with Command-Return.
struct InputText: UIViewRepresentable {
    let store: Store
    let text: String // only so SwiftUI updates this view when it changes; what counts is store.input
    @Binding var focused: Bool
    let canPaste: Bool
    let submit: () -> Void
    let paste: (Data) -> Void

    final class Box: UITextView {
        var canPaste = true, submit: () -> Void = {}, take: (Data) -> Void = { _ in }
        override func canPerformAction(_ a: Selector, withSender s: Any?) -> Bool {
            if a == #selector(paste(_:)), canPaste, UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(a, withSender: s)
        }
        override func paste(_ s: Any?) {
            let p = UIPasteboard.general
            if canPaste, p.hasImages, !p.hasStrings { for i in p.images ?? [] { if let d = i.jpegData(compressionQuality: 0.95) { take(d) } } } else { super.paste(s) }
        }
        override var keyCommands: [UIKeyCommand]? { [UIKeyCommand(title: "Send", action: #selector(go), input: "\r", modifierFlags: .command)] }
        @objc private func go() { submit() }
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: InputText
        init(_ p: InputText) { parent = p }
        func textViewDidChange(_ v: UITextView) {
            let t = v.text ?? ""
            typing = true; defer { typing = false }
            known = t
            let h = v.sizeThatFits(CGSize(width: v.bounds.width, height: .greatestFiniteMagnitude)).height
            // Animated only when something around the text changes: its height, or the first letter.
            if h != height || t.isEmpty != parent.store.input.isEmpty { withAnimation(Move.snap) { parent.store.input = t } } else { parent.store.input = t }
            height = h
        }
        private var height: CGFloat = 0
        // The text both sides agreed on last. An update can land between a key press and the change it
        // reports; the store's text is older than the view's then, and must not replace it.
        var known = ""
        // Between the two lines that note a typed letter here and in the store, an update (the animation
        // starts one, and a reply being written brings many) would see the store's older text.
        var typing = false
        #if DEBUG
        private var typed = ""
        func textView(_ v: UITextView, shouldChangeTextIn r: NSRange, replacementText t: String) -> Bool {
            if ProcessInfo.processInfo.environment["TEST_BRIDGE"] != nil { typed += t; v.accessibilityLabel = "Message|" + typed.suffix(60) } // every key the tests press
            return true
        }
        #endif
        // What the last update asked for. `focused` can be a moment old too, so only a change in it counts:
        // an old value must not close a keyboard that just opened, or open one that just closed.
        var asked = false
        func textViewDidBeginEditing(_ v: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ v: UITextView) { parent.focused = false }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> Box {
        let v = Box()
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.font = Geist.ui(16)
        v.textColor = UIColor(C.text)
        v.textContainerInset = UIEdgeInsets(top: 9, left: 0, bottom: 9, right: 0)
        v.textContainer.lineFragmentPadding = 4
        v.isScrollEnabled = false
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        v.accessibilityIdentifier = "input"
        v.accessibilityLabel = "Message"
        return v
    }
    func updateUIView(_ v: Box, context: Context) {
        context.coordinator.parent = self
        v.canPaste = canPaste; v.submit = submit; v.take = paste
        let now = store.input // not `text`: that one can be a few letters behind fast typing
        if !context.coordinator.typing, now != context.coordinator.known {
            context.coordinator.known = now
            if v.text != now { v.text = now; v.selectedRange = NSRange(location: (now as NSString).length, length: 0) }
        }
        let c = context.coordinator
        guard focused != c.asked else { return }
        c.asked = focused
        // Nothing in the app closes the keyboard through `focused`; UIKit does that and reports it.
        if focused { DispatchQueue.main.async { if !v.isFirstResponder, v.window == nil || !v.becomeFirstResponder() { c.parent.focused = false } } }
    }
    func sizeThatFits(_ p: ProposedViewSize, uiView v: Box, context: Context) -> CGSize? {
        guard let w = p.width, w.isFinite, w > 0 else { return nil }
        let h = v.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height, cap: CGFloat = 180
        let scroll = h > cap
        if v.isScrollEnabled != scroll { DispatchQueue.main.async { v.isScrollEnabled = scroll } }
        return CGSize(width: w, height: min(max(h, 40), cap))
    }
}

struct Camera: UIViewControllerRepresentable {
    let done: (Data?) -> Void
    @Environment(\.dismiss) private var dismiss
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: Camera
        init(_ p: Camera) { parent = p }
        func imagePickerController(_ c: UIImagePickerController, didFinishPickingMediaWithInfo i: [UIImagePickerController.InfoKey: Any]) { parent.done((i[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95)); parent.dismiss() }
        func imagePickerControllerDidCancel(_ c: UIImagePickerController) { parent.done(nil); parent.dismiss() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController { let c = UIImagePickerController(); c.sourceType = .camera; c.delegate = context.coordinator; return c }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
}
