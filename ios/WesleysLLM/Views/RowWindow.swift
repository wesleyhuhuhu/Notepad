import SwiftUI
import UIKit

// Which of the conversation's rows exist: those on screen and some around it. The rest is empty
// space of the same height, so a session with thousands of steps is as light as a short one.
// (SwiftUI's own LazyVStack does this too, but can go on correcting its guesses forever when
// messages change near the end of a long chat, which freezes the app.)
// A row's height is guessed until it has been on screen once. When a row above the screen turns
// out different, the view moves along with it, so what you're reading stays where it is.
@MainActor @Observable final class RowWindow {
    struct Key: Hashable { let s: String; var b: UUID? }
    static let lead: CGFloat = 20 // the space above the first row

    private var tick = 0 // goes up when scrolling needs other rows
    @ObservationIgnored private var chat = ""
    @ObservationIgnored private var keys: [Key] = []
    @ObservationIgnored private var heights: [CGFloat] = []
    @ObservationIgnored private var place: [Key: Int] = [:]
    @ObservationIgnored private var known: [Key: CGFloat] = [:]
    @ObservationIgnored private var guessed: [Key: CGFloat] = [:]
    @ObservationIgnored private var range = 0..<0
    @ObservationIgnored private var top: CGFloat = 0 // of the screen, counted from the first row
    @ObservationIgnored private var screen: CGFloat = 800
    @ObservationIgnored private var width: CGFloat = 390
    @ObservationIgnored private var openedAt: CFTimeInterval = 0 // until its end is on screen
    @ObservationIgnored var move: (CGFloat) -> Void = { _ in }

    // The rows to show now, and the space above and below them.
    func show(_ rows: [Row], chat id: String) -> (above: CGFloat, rows: [Row], below: CGFloat) {
        _ = tick
        let other = id != chat
        if other { known = [:]; guessed = [:]; chat = id; openedAt = CACurrentMediaTime() }
        let new = rows.map(\.id)
        if other || new != keys {
            let toEnd = range.upperBound >= keys.count
            let first = range.isEmpty ? nil : keys[range.lowerBound], last = range.isEmpty ? nil : keys[range.upperBound - 1]
            keys = new
            place = Dictionary(new.enumerated().map { ($1, $0) }) { a, _ in a }
            heights = rows.enumerated().map { i, r in known[new[i]] ?? guess(r, new[i]) }
            // The same rows as before, plus what was added at the end if that was showing.
            let lo = first.flatMap { place[$0] } ?? range.lowerBound, hi = toEnd ? new.count : last.flatMap { place[$0] }.map { $0 + 1 } ?? min(range.upperBound, new.count)
            range = other || range.isEmpty || lo >= hi ? tail() : lo..<hi
        }
        return (sum(0..<range.lowerBound), Array(rows[range]), sum(range.upperBound..<heights.count))
    }

    // A row was laid out.
    func measured(_ key: Key, _ height: CGFloat) {
        guard let i = place[key], height > 0 else { return }
        let new = known.updateValue(height, forKey: key) == nil
        let change = height - heights[i]
        guard abs(change) > 0.5 else { return }
        let start = sum(0..<i), bottom = start + heights[i]
        heights[i] = height
        // One that's partly above the screen grows upwards the first time, and downwards after that,
        // e.g. when you open a step in it.
        if bottom <= top + 1 || (new && start < top) { top += change; move(change) }
    }

    // The part of the content that's on screen has changed.
    func fit(top y: CGFloat, screen h: CGFloat, width w: CGFloat) {
        top = y - Self.lead; screen = max(200, h); width = max(200, w)
        guard !keys.isEmpty else { return }
        if openedAt > 0 {
            // A chat opens at its end; the place the last one was at doesn't count.
            guard top + screen * 2 > sum(0..<heights.count) || CACurrentMediaTime() - openedAt > 1 else { return }
            openedAt = 0
        }
        let need = rows(from: top - screen * 0.6, to: top + screen * 1.6)
        if range.lowerBound <= need.lowerBound, range.upperBound >= need.upperBound, sum(range) < screen * 7 { return }
        let new = rows(from: top - screen * 1.7, to: top + screen * 2.7)
        guard new != range else { return }
        range = new
        tick += 1
    }

    private func sum(_ r: Range<Int>) -> CGFloat { heights[r].reduce(0, +) }
    private func rows(from a: CGFloat, to b: CGFloat) -> Range<Int> {
        var y: CGFloat = 0, lo: Int?, hi = 0
        for (i, h) in heights.enumerated() {
            if y >= b, lo != nil { break }
            y += h
            if lo == nil, y > a { lo = i }
            hi = i + 1
        }
        return (lo ?? heights.count - 1)..<hi
    }
    // The end of the conversation, where a chat opens.
    private func tail() -> Range<Int> {
        var i = heights.count, y: CGFloat = 0
        while i > 0, y < screen * 2.7 { i -= 1; y += heights[i] }
        return i..<heights.count
    }
    private func guess(_ r: Row, _ k: Key) -> CGFloat {
        if let g = guessed[k] { return g }
        func text(_ s: String) -> CGFloat { CGFloat(s.utf8.count) * 200 / width + CGFloat(s.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }) * 10 + 24 }
        let g: CGFloat = switch r {
        case .message(let m): m.role == "assistant" ? 60 + text(m.content) : m.role == "user" ? 90 + text(m.content) : 80
        case .step(_, let b, _): b.kind == .text ? 16 + text(b.text) : 40
        case .end: 68
        case .bar: 130
        case .undo: 70
        case .welcome, .codeWelcome: 420
        }
        guessed[k] = g
        return g
    }
}
