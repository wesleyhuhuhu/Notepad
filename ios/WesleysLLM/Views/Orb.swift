import SwiftUI

// Where the orb is in its motion. It eases from one phase's look to the next.
@MainActor final class OrbClock {
    struct Look { let speed: Double, e: Double, c: [SIMD3<Double>] }
    static let looks: [Phase: Look] = [
        .idle: Look(speed: 0.55, e: 0, c: [[0.33, 0.27, 0.93], [0.70, 0.28, 0.96], [0.22, 0.70, 0.98]]),
        .read: Look(speed: 1.1, e: 0.4, c: [[0.13, 0.32, 0.93], [0.30, 0.42, 1], [0.30, 0.88, 1]]),
        .think: Look(speed: 1.9, e: 0.8, c: [[0.36, 0.22, 0.92], [0.78, 0.26, 0.95], [1, 0.52, 0.82]]),
        .write: Look(speed: 2.6, e: 1, c: [[0.28, 0.28, 0.97], [0.68, 0.30, 1], [0.30, 0.84, 1]]),
        .wait: Look(speed: 0.3, e: 0.1, c: [[0.80, 0.42, 0.08], [0.98, 0.66, 0.18], [1, 0.86, 0.48]]),
    ]
    var clock = 20.0, e = 0.0, speed = 0.55, c = looks[.idle]!.c
    private var last: Date?
    func step(to phase: Phase, at now: Date) {
        guard now != last else { return }
        let dt = min(0.1, max(0, last.map { now.timeIntervalSince($0) } ?? 0)), to = Self.looks[phase]!, k = Move.calm ? 1 : 1 - exp(-dt * 3.2)
        last = now
        e += (to.e - e) * k; speed += (to.speed - speed) * k
        for i in 0..<3 { c[i] += (to.c[i] - c[i]) * k }
        clock += dt * speed
    }
}

struct Orb: View {
    var size: CGFloat
    var phase: Phase = .idle
    @State private var clock = OrbClock()
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: Move.calm)) { t in
            let _ = clock.step(to: phase, at: t.date)
            Rectangle().fill(.white).colorEffect(ShaderLibrary.orb(
                .float2(size, size), .float(clock.clock), .float(clock.e), .float(scheme == .light ? 1 : 0),
                .float3(clock.c[0].x, clock.c[0].y, clock.c[0].z), .float3(clock.c[1].x, clock.c[1].y, clock.c[1].z), .float3(clock.c[2].x, clock.c[2].y, clock.c[2].z)))
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Soft light behind everything. It drifts while the model works in the open chat.
struct Aurora: View {
    let working: Bool
    @State private var drift = false
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                C.bg
                Group {
                    glow(C.aurora1, w * 1.3, h * 0.9).position(x: w * 0.80, y: h * 0.10)
                    glow(C.aurora2, w * 1.2, h * 0.8).position(x: w * 0.22, y: h * 0.92)
                    glow(C.aurora3, w * 1.1, h * 0.7).position(x: w * 1.0, y: h * 0.72)
                }
                .opacity(working ? 1 : 0.75)
                .scaleEffect(drift ? 1.12 : 1).offset(x: drift ? -w * 0.06 : 0, y: drift ? h * 0.04 : 0)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.4), value: working)
        .onChange(of: working, initial: true) { _, on in
            guard !Move.calm else { return }
            if on { withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { drift = true } } else { withAnimation(.easeInOut(duration: 2)) { drift = false } }
        }
        .accessibilityHidden(true)
    }
    private func glow(_ c: Color, _ w: CGFloat, _ h: CGFloat) -> some View {
        EllipticalGradient(colors: [c, c.opacity(0)], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5).frame(width: w, height: h)
    }
}

// A light running around the message box while the model works; amber and still while it waits for you.
struct WorkRing: View {
    let phase: Phase
    let radius: CGFloat
    var glow = false // the soft light around it, drawn behind the box
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if phase == .wait { if !glow { shape.strokeBorder(C.warn.opacity(0.6), lineWidth: 1.5).transition(.opacity) } } else if phase != .idle {
                TimelineView(.animation(paused: Move.calm)) { t in
                    let a = Angle.degrees((t.date.timeIntervalSinceReferenceDate / 3.2).truncatingRemainder(dividingBy: 1) * 360)
                    let g = AngularGradient(stops: [.init(color: .clear, location: 0), .init(color: .clear, location: 0.5), .init(color: C.accent3, location: 0.66), .init(color: C.accent, location: 0.78), .init(color: C.accent2, location: 0.9), .init(color: .clear, location: 1)], center: .center, angle: a)
                    if glow { shape.stroke(g, lineWidth: 9).blur(radius: 9).opacity(0.7) } else { shape.strokeBorder(g, lineWidth: 1.6) }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: phase == .idle).animation(.easeInOut(duration: 0.4), value: phase == .wait)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct Pulse: ViewModifier {
    var on = true, low = 0.35, time = 0.6
    @State private var dim = false
    func body(content: Content) -> some View {
        content.opacity(on && dim ? low : 1)
            .onChange(of: on, initial: true) { _, o in
                if o, !Move.calm { withAnimation(.easeInOut(duration: time).repeatForever(autoreverses: true)) { dim = true } } else { withAnimation(.default) { dim = false } }
            }
    }
}

struct Spinner: View {
    var size: CGFloat = 14, width: CGFloat = 2, color: AnyShapeStyle = AnyShapeStyle(C.accent)
    @State private var on = false
    var body: some View {
        Circle().trim(from: 0, to: 0.72).stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
            .rotationEffect(.degrees(on ? 360 : 0)).frame(width: size, height: size)
            .onAppear { withAnimation(.linear(duration: 0.8).repeatForever(autoreverses: false)) { on = true } }
    }
}

struct Dot: View {
    let kind: String
    var size: CGFloat = 8
    private var color: Color { ["ok": C.ok, "unseen": C.ok, "bad": C.bad, "error": C.bad, "warn": C.warn, "busy": C.warn, "approval": C.warn, "running": C.accent, "queued": C.muted][kind] ?? C.faint.opacity(0.7) }
    @State private var ping = false
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .background { if kind != "", kind != "queued", kind != "error" { Circle().fill(color.opacity(0.22)).padding(-3) } }
            .background { if kind == "approval", !Move.calm { Circle().stroke(color, lineWidth: 1.5).scaleEffect(ping ? 2.6 : 1).opacity(ping ? 0 : 0.8).onAppear { withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { ping = true } } } }
            .modifier(Pulse(on: kind == "busy" || kind == "running"))
            .animation(.easeInOut(duration: 0.3), value: kind)
    }
}
