import SwiftUI
import UIKit

// Keeps the conversation at its end while text arrives, gliding there at the screen's own refresh
// rate. Scrolling up stops it; coming back near the end starts it again ("near" is generous, since
// text keeps arriving while you scroll). As on the website, only an upward move by you stops it.
@MainActor final class Follower: NSObject {
    var onAway: (Bool) -> Void = { _ in }
    var onMove: (UIScrollView) -> Void = { _ in } // another part of the conversation is on screen
    private weak var view: UIScrollView?
    private var watching: [NSKeyValueObservation] = []
    private var link: CADisplayLink?
    private var stick = true, away = false, ours = false
    private var goal: (() -> CGFloat?)? // gliding to another place than the end
    private var lastTop: CGFloat = 0, lastBounds = CGSize.zero
    private var last: CFTimeInterval = 0, atOnceUntil: CFTimeInterval = 0, haltedUntil: CFTimeInterval = 0
    #if DEBUG
    static var halts = 0 // for the tests: how many moving pages a button has stopped
    #endif

    func attach(_ v: UIScrollView) {
        guard v !== view else { return }
        view = v
        watching = [
            v.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
            v.observe(\.bounds) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed() } },
        ]
        open()
    }
    // Another chat: straight to its end, and held there while its messages are being measured.
    func open() {
        halt()
        stick = true; goal = nil
        atOnceUntil = CACurrentMediaTime() + 0.6
        run()
    }
    func toEnd() { halt(); stick = true; goal = nil; run() }
    // Glides to another place, counted from the top, and stays there.
    func go(to place: @escaping () -> CGFloat?) {
        halt()
        stick = false; goal = place; atOnceUntil = 0
        run()
    }
    // Stops a page that is still moving from a swipe, or on its way to the top. A finger on it keeps it.
    func halt() {
        guard let v = view, !held(v), v.isDecelerating || v.isScrollAnimating else { return }
        #if DEBUG
        Self.halts += 1
        #endif
        v.stopScrollingAndZooming()
        haltedUntil = CACurrentMediaTime() + 0.2
        lastTop = v.contentOffset.y
    }
    // Something above the screen turned out taller or shorter.
    func shift(_ y: CGFloat) {
        guard let v = view, !v.isScrollAnimating else { return }
        ours = true
        v.contentOffset.y = max(-v.adjustedContentInset.top, v.contentOffset.y + y)
        ours = false
        lastTop += y
    }

    private func end(_ v: UIScrollView) -> CGFloat { max(-v.adjustedContentInset.top, v.contentSize.height + v.adjustedContentInset.bottom - v.bounds.height) }
    private func held(_ v: UIScrollView) -> Bool { v.isTracking || (v.isDragging && !v.isDecelerating) }
    private func touching(_ v: UIScrollView) -> Bool { v.isTracking || v.isDragging || v.isDecelerating }

    private func changed() {
        guard let v = view, !ours else { return }
        onMove(v)
        let y = v.contentOffset.y, below = end(v) - y, resized = v.bounds.size != lastBounds
        if touching(v) {
            atOnceUntil = 0
            if y < lastTop - 1, below > 24 { stick = false }
            if below <= 64, y >= lastTop { stick = true }
        } else if v.isScrollAnimating, y < lastTop { stick = false } // a tap on the status bar
        lastTop = y; lastBounds = v.bounds.size
        if stick, !touching(v), !v.isScrollAnimating {
            // The keyboard or a longer draft changes the space: the end moves along with it.
            if resized, below > 0 { put(v, end(v)) } else if below > 0.5 { run() }
        }
        let far = end(v) - v.contentOffset.y > 200 && (link == nil || goal != nil)
        if far != away { away = far; DispatchQueue.main.async { self.onAway(far) } }
    }
    private func put(_ v: UIScrollView, _ y: CGFloat) {
        ours = true
        v.contentOffset.y = y
        ours = false
        onMove(v)
        lastTop = v.contentOffset.y; lastBounds = v.bounds.size
    }
    private func run() {
        guard link == nil, view != nil else { return }
        last = 0
        let l = CADisplayLink(target: self, selector: #selector(step))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    private func rest() { link?.invalidate(); link = nil; goal = nil; changed() }
    @objc private func step(_ l: CADisplayLink) {
        guard let v = view, stick || goal != nil, !held(v) else { return rest() }
        if v.isDecelerating || v.isScrollAnimating {
            guard l.timestamp < haltedUntil else { return rest() }
            v.stopScrollingAndZooming() // a button stopped it, and it hasn't let go yet
        }
        if let goal { return glide(v, l, goal()) }
        let to = end(v), y = v.contentOffset.y, gap = to - y, held = l.timestamp < atOnceUntil
        let dt = last == 0 ? 1 / 120 : min(0.05, l.timestamp - last)
        last = l.timestamp
        if held || Move.calm || abs(gap) < 0.6 {
            if abs(gap) > 0.01 { put(v, to) }
            if !held { rest() }
            return
        }
        // From far away: the last stretch is enough to see where it's going.
        let from = max(y, to - v.bounds.height * 2.5)
        put(v, from + max(0.5, (to - from) * (1 - exp(-dt * 15))) * (gap > 0 ? 1 : 0) + (gap < 0 ? gap : 0))
    }
    // The same movement, to another place.
    private func glide(_ v: UIScrollView, _ l: CADisplayLink, _ place: CGFloat?) {
        guard let place else { return rest() }
        let to = min(end(v), place - v.adjustedContentInset.top), y = v.contentOffset.y, gap = to - y
        let dt = last == 0 ? 1 / 120 : min(0.05, l.timestamp - last)
        last = l.timestamp
        if Move.calm || abs(gap) < 0.6 {
            put(v, to)
            // Arrived, but a row there may only now get its real height: hold on for a moment.
            if atOnceUntil == 0 { atOnceUntil = l.timestamp + 0.25 } else if l.timestamp > atOnceUntil { atOnceUntil = 0; rest() }
            return
        }
        let far = v.bounds.height * 2.5, from = min(max(y, to - far), to + far), move = (to - from) * (1 - exp(-dt * 13))
        put(v, abs(to - from) < 0.5 ? to : from + (abs(move) < 0.5 ? (gap > 0 ? 0.5 : -0.5) : move))
    }
}

// Finds the scroll view this sits in.
struct ScrollFinder: UIViewRepresentable {
    let follower: Follower
    final class Probe: UIView {
        var found: (UIScrollView) -> Void = { _ in }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var v = superview
            while let u = v { if let s = u as? UIScrollView { found(s); return }; v = u.superview }
        }
    }
    func makeUIView(context: Context) -> Probe {
        let p = Probe()
        p.isUserInteractionEnabled = false
        p.found = { [weak follower] in follower?.attach($0) }
        return p
    }
    func updateUIView(_ v: Probe, context: Context) {}
}
