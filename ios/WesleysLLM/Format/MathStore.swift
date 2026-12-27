import SwiftUI
import WebKit

struct Formula: Hashable { let tex: String, display: Bool }

struct DrawnMath {
    let image: UIImage? // nil: KaTeX couldn't read it, so it's shown as written
    let depth: CGFloat // how far it reaches below the line
    let colored: Bool // it sets its own colours
}

// Draws formulas with the website's KaTeX, in a small web page that's never seen, and keeps them
// as pictures the native text can hold. They take the text's colour.
@MainActor final class MathStore: NSObject, WKNavigationDelegate {
    static let shared = MathStore()
    private(set) var drawn: [Formula: DrawnMath] = [:]
    private var web: WKWebView?
    private var loaded = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var last: Task<Void, Never>?
    private let pad: CGFloat = 2
    private var tries: [Formula: Int] = [:]

    private func start() async -> WKWebView? {
        if web == nil {
            guard let html = Bundle.main.url(forResource: "math", withExtension: "html"), let dir = Bundle.main.resourceURL else { return nil }
            let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 1600, height: 1200))
            w.isOpaque = false
            w.backgroundColor = .clear
            w.scrollView.backgroundColor = .clear
            w.scrollView.contentInsetAdjustmentBehavior = .never // the pictures are cut out by position
            w.navigationDelegate = self
            w.isUserInteractionEnabled = false
            w.accessibilityElementsHidden = true
            web = w
            let win = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow ?? ($0 as? UIWindowScene)?.windows.first }.first
            win?.insertSubview(w, at: 0) // behind the app
            #if DEBUG
            if ProcessInfo.processInfo.environment["TEST_SLOWMATH"] != nil { // a page that takes very long to start
                Task { try? await Task.sleep(for: .seconds(100)); w.loadFileURL(html, allowingReadAccessTo: dir) }
            } else { w.loadFileURL(html, allowingReadAccessTo: dir) }
            #else
            w.loadFileURL(html, allowingReadAccessTo: dir)
            #endif
        }
        if !loaded { await withCheckedContinuation { waiters.append($0) } }
        return loaded ? web : nil
    }
    private func done(_ ok: Bool) {
        loaded = ok
        if !ok { web?.removeFromSuperview(); web = nil }
        waiters.forEach { $0.resume() }
        waiters = []
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { done(true) }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { done(false) }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { done(false) }
    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { done(false) }

    // One batch at a time. Returns true if something new was drawn.
    func draw(_ list: [Formula]) async -> Bool {
        let before = last
        let job = Task { await before?.value; await self.run(list) }
        last = job
        await job.value
        return true
    }
    // For the middle of a sentence. Text shows a picture's own colours, so it's painted in the text's.
    private struct Ink: Hashable { let f: Formula, color: UIColor }
    private var inked: [Ink: UIImage] = [:]
    func inline(_ f: Formula, _ color: UIColor) -> (image: UIImage, depth: CGFloat)? {
        guard let d = drawn[f], let img = d.image else { return nil }
        if d.colored { return (img, d.depth) }
        let key = Ink(f: f, color: color)
        if let i = inked[key] { return (i, d.depth) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = img.scale
        format.opaque = false
        let i = UIGraphicsImageRenderer(size: img.size, format: format).image { x in
            img.withRenderingMode(.alwaysOriginal).draw(at: .zero)
            color.setFill()
            x.fill(CGRect(origin: .zero, size: img.size), blendMode: .sourceIn)
        }.withRenderingMode(.alwaysOriginal)
        inked[key] = i
        return (i, d.depth)
    }
    private static func blank(_ i: UIImage) -> Bool {
        guard let c = i.cgImage else { return true }
        let w = min(c.width, 300), h = min(c.height, 120)
        guard w > 0, h > 0, let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return true }
        x.draw(c, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = x.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        return !(0..<w * h).contains { p[$0] > 40 }
    }
    private func run(_ list: [Formula]) async {
        let todo = list.filter { drawn[$0] == nil }
        guard !todo.isEmpty, let web = await start() else { return }
        for from in stride(from: 0, to: todo.count, by: 10) {
            let part = Array(todo[from..<min(from + 10, todo.count)])
            let args: [String: Any] = ["items": part.map { ["tex": $0.tex, "display": $0.display] as [String: Any] }, "size": Geist.scaled(15) * 1.12, "ink": web.traitCollection.userInterfaceStyle == .dark ? "#efeff8" : "#17152a"]
            guard let boxes = try? await web.callAsyncJavaScript("return await draw(items, size, ink)", arguments: args, contentWorld: .page) as? [[String: Any]], boxes.count == part.count else { continue }
            for (f, b) in zip(part, boxes) {
                guard b.flag("ok") == true, let w = b.dbl("w"), let h = b.dbl("h"), w > 0, h > 0 else { drawn[f] = DrawnMath(image: nil, depth: 0, colored: false); continue }
                let c = WKSnapshotConfiguration()
                c.rect = CGRect(x: (b.dbl("x") ?? 0) - pad, y: (b.dbl("y") ?? 0) - pad, width: w + pad * 2, height: h + pad * 2)
                let colored = f.tex.range(of: #"\\(text|f?c)?color|\\href"#, options: .regularExpression) != nil
                // The page may need a moment to get a new formula on screen.
                var img: UIImage?
                for wait in [0, 30, 80, 200] {
                    if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                    img = try? await web.takeSnapshot(configuration: c)
                    if let i = img, !Self.blank(i) { break }
                    img = nil
                }
                if img == nil {
                    tries[f, default: 0] += 1
                    if tries[f]! < 5 { continue } // asked for again (BodyModel.draw)
                }
                drawn[f] = DrawnMath(image: img.map { colored ? $0.withRenderingMode(.alwaysOriginal) : $0.withRenderingMode(.alwaysTemplate) }, depth: (b.dbl("depth") ?? 0) + pad, colored: colored)
            }
        }
    }
}
