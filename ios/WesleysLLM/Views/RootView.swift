import SwiftUI
import UIKit

struct RootView: View {
    @Environment(Store.self) private var store
    @State private var drag: CGFloat = 0 // how far the finger has moved the chat list
    @State private var frames: [Menu: CGRect] = [:]

    var body: some View {
        @Bindable var store = store
        GeometryReader { g in
            let wide = g.size.width > 860
            let side = min(300, g.size.width * 0.86)
            // On an iPhone without a home button the last row reaches down to just above the bar for the swipe
            // up, instead of leaving that strip empty. With the keyboard open it sits right on that.
            let bar = g.safeAreaInsets.bottom, low: CGFloat = !wide && bar > 25 && bar < 45 ? 32 - bar : 8
            // 0 closed, 1 open, following the finger in between.
            let open = wide ? 0 : max(0, min(1, (store.sideOpen ? 1 : 0) + drag / side))
            ZStack(alignment: .topLeading) {
                Aurora(working: store.running)
                if store.signedOut { SignInView().disabled(store.ask != nil).transition(.opacity) } else {
                    HStack(spacing: 0) {
                        if wide {
                            SideView(wide: true).frame(width: 276).background(C.side.ignoresSafeArea())
                            Rectangle().fill(C.border).frame(width: 1).ignoresSafeArea()
                        }
                        ChatScreen(wide: wide, low: low, frames: $frames)
                            .frame(maxWidth: .infinity)
                    }
                    .scaleEffect(1 - 0.035 * open, anchor: .trailing)
                    .blur(radius: 1.5 * open)
                    .disabled(store.ask != nil)
                    .transition(.opacity)
                }
                if !wide, !store.signedOut {
                    C.scrim.opacity(open).ignoresSafeArea().allowsHitTesting(open > 0.5)
                        .onTapGesture { close() }.accessibilityHidden(true)
                    SideView(wide: false)
                        .frame(width: side)
                        .background(C.panel.ignoresSafeArea())
                        .overlay(alignment: .trailing) { Rectangle().fill(C.border).frame(width: 1).ignoresSafeArea() }
                        .shadow(color: C.shadow.opacity(open), radius: 30, x: 8)
                        .offset(x: (open - 1) * (side + 40))
                        .accessibilityHidden(open < 0.5)
                }
                MenuLayer(frames: frames, screen: g.size)
                if let a = store.ask, store.sheet == nil { AskCard(ask: a).id(a.id).transition(.opacity) }
            }
            .gesture(SidePan(enabled: !wide && !store.signedOut && store.ask == nil && store.menu == nil, isOpen: store.sideOpen) { x, v, ended in
                if !ended {
                    if drag == 0 { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                    drag = store.sideOpen ? min(0, x) : max(0, x)
                    return
                }
                let at = (store.sideOpen ? 1 : 0) + drag / side, to = abs(v) > 350 ? v > 0 : at > 0.5
                if to != store.sideOpen { Haptic.tap() }
                withAnimation(Move.calm ? nil : .interpolatingSpring(duration: 0.38, bounce: 0.12, initialVelocity: min(8, abs(v) / side))) { store.sideOpen = to; drag = 0 }
            })
        }
        .coordinateSpace(.named("root"))
        .sheet(item: $store.sheet) { s in
            Group {
                switch s {
                case .settings: SettingsSheet()
                case .compact: CompactSheet()
                case .project: ProjectSheet(forCode: false)
                case .codepad: CodepadSheet()
                case .notes: NotesSheet()
                }
            }
            .overlay { if let a = store.ask { AskCard(ask: a).id(a.id).transition(.opacity) } } // asked from a sheet: on top of it
            .animation(Move.snap, value: store.ask?.id)
            .environment(store)
            .presentationCornerRadius(26)
            .presentationBackground(C.panel)
            .preferredColorScheme(store.theme == "light" ? .light : store.theme == "dark" ? .dark : nil)
            .tint(C.accent)
        }
        .animation(Move.snap, value: store.ask?.id)
    }
    private func close() { withAnimation(Move.soft) { store.sideOpen = false } }
}

// A sideways swipe anywhere moves the chat list with your finger. It leaves things that scroll
// sideways themselves (code, tables) and text boxes alone.
struct SidePan: UIGestureRecognizerRepresentable {
    let enabled: Bool, isOpen: Bool
    let moved: (CGFloat, CGFloat, Bool) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true, isOpen = false
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard enabled, let p = g as? UIPanGestureRecognizer, let view = p.view else { return false }
            let v = p.velocity(in: view)
            guard abs(v.x) > abs(v.y) * 1.4, isOpen ? v.x < 0 : v.x > 0 else { return false }
            var hit = view.hitTest(p.location(in: view), with: nil)
            while let h = hit {
                if let s = h as? UIScrollView, !(s is UITextView), s.contentSize.width > s.bounds.width + 2 { return false }
                hit = h.superview
            }
            return true
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith o: UIGestureRecognizer) -> Bool { false }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        return g
    }
    func updateUIGestureRecognizer(_ g: UIPanGestureRecognizer, context: Context) { context.coordinator.enabled = enabled; context.coordinator.isOpen = isOpen }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let x = g.translation(in: g.view).x, v = g.velocity(in: g.view).x
        switch g.state {
        case .began, .changed: moved(x, v, false)
        case .ended, .cancelled, .failed: moved(x, v, true)
        default: break
        }
    }
}

// The site's own dialog for questions, instead of the system's.
struct AskCard: View {
    @Environment(Store.self) private var store
    let ask: Ask
    @State private var text = ""
    @State private var shown = false
    @FocusState private var typing: Bool
    var body: some View {
        ZStack {
            C.scrim.background(.ultraThinMaterial.opacity(0.5)).ignoresSafeArea().onTapGesture { end(nil) }
            VStack(alignment: .leading, spacing: 0) {
                Text(ask.title).font(.g(19, 650)).foregroundStyle(C.text).accessibilityAddTraits(.isHeader)
                if !ask.text.isEmpty { Text(ask.text).font(.g(14)).foregroundStyle(C.muted).lineSpacing(3).padding(.top, 8).fixedSize(horizontal: false, vertical: true) }
                if ask.value != nil {
                    TextField("", text: $text).font(.g(16)).focused($typing).submitLabel(.done).onSubmit { end(text) }
                        .modifier(Field(focused: typing)).padding(.top, 14).accessibilityIdentifier("askField")
                }
                HStack(spacing: 8) {
                    Spacer()
                    if !ask.only { Button("Cancel") { end(nil) }.buttonStyle(Plain()) }
                    Button(ask.ok) { end(text) }.buttonStyle(Primary(danger: ask.danger)).accessibilityIdentifier("askOK")
                }
                .padding(.top, 20)
            }
            .padding(22).frame(maxWidth: 400)
            .background(C.panel, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(C.border))
            .shadow(color: C.shadow, radius: 40, y: 20)
            .padding(20)
            .scaleEffect(shown ? 1 : 0.9).opacity(shown ? 1 : 0)
        }
        .accessibilityAddTraits(.isModal)
        .onAppear { text = ask.value ?? ""; typing = ask.value != nil; withAnimation(Move.pop) { shown = true } }
    }
    private func end(_ r: String?) { typing = false; let a = ask; store.ask = nil; a.done(r) }
}

// ---- shared pieces
struct Primary: ButtonStyle {
    var danger = false, round = false
    @Environment(\.isEnabled) private var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.g(15, 550)).foregroundStyle(.white).padding(.horizontal, 16).frame(minHeight: 38)
            .background { let s = RoundedRectangle(cornerRadius: 11, style: .continuous); if danger { s.fill(C.bad.mixed(.black, 0.12)) } else { s.fill(C.fill) } }
            .overlay(alignment: .top) { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center)) }
            .shadow(color: (danger ? C.bad : C.accent).opacity(on ? 0.35 : 0), radius: 9, y: 5)
            .opacity(on ? 1 : 0.5).scaleEffect(c.isPressed && !Move.calm ? 0.95 : 1).brightness(c.isPressed ? 0.06 : 0)
            .animation(Move.snap, value: c.isPressed)
    }
}
struct Plain: ButtonStyle {
    var full = false
    @Environment(\.isEnabled) private var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.g(15, 500)).foregroundStyle(C.text).lineLimit(1).padding(.horizontal, 14).frame(maxWidth: full ? .infinity : nil, minHeight: 38)
            .background(c.isPressed ? C.chip : C.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(C.borderStrong))
            .opacity(on ? 1 : 0.5).scaleEffect(c.isPressed && !Move.calm ? 0.96 : 1).animation(Move.snap, value: c.isPressed)
    }
}
struct Field: ViewModifier {
    var focused = false
    func body(content: Content) -> some View {
        content.padding(.horizontal, 12).padding(.vertical, 10)
            .background(C.panel, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(focused ? C.borderStrong.mixed(C.accent, 0.6) : C.borderStrong))
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(C.accent.opacity(focused ? 0.2 : 0)).padding(-3))
            .animation(Move.fade, value: focused)
    }
}
struct Segments: View {
    let options: [(id: String, label: String)]
    let value: String
    var disabled: Set<String> = []
    let pick: (String) -> Void
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.id) { o in
                Button { if o.id != value { Haptic.pick(); pick(o.id) } } label: {
                    Text(o.label).font(.g(13, 550)).lineLimit(1).foregroundStyle(o.id == value ? C.text : C.muted).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 30)
                        .background { if o.id == value { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(C.panel).shadow(color: C.shadow.opacity(0.6), radius: 3, y: 1).overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(C.border)).matchedGeometryEffect(id: "on", in: ns) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(disabled.contains(o.id)).opacity(disabled.contains(o.id) ? 0.5 : 1)
                .accessibilityAddTraits(o.id == value ? .isSelected : [])
            }
        }
        .padding(3).background(C.chip, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(C.border))
        .animation(Move.snap, value: value)
    }
}
