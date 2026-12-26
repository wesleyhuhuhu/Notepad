import SwiftUI
import UIKit
import CoreText

// The website's colours (docs/index.html, :root), light and dark.
extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

private func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
    Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: da) : UIColor(hex: light, alpha: la) })
}

enum C {
    static let bg = dyn(0xf7f6fd, 0x0a0a11)
    static let panel = dyn(0xffffff, 0x13131d)
    static let side = dyn(0xfbfaff, 0x0e0e17)
    static let text = dyn(0x17152a, 0xefeff8)
    static let muted = dyn(0x5f6079, 0xa0a2b8)
    static let faint = dyn(0x74768d, 0x7f8299)
    static let border = dyn(0xe7e5f2, 0x232331)
    static let borderStrong = dyn(0xd6d3e6, 0x343448)
    static let accent = dyn(0x5b4ff0, 0x9492ff)
    static let accent2 = dyn(0xa03df0, 0xc583ff)
    static let accent3 = dyn(0x0ea5e9, 0x56d0ff)
    static let accentSoft = dyn(0xefedff, 0x1f1d3d)
    static let codeBg = dyn(0xf3f2fa, 0x1b1b29)
    static let preBg = dyn(0x12111d, 0x0d0d17)
    static let preText = Color(UIColor(hex: 0xe9e8f6))
    static let chip = dyn(0xf2f0fa, 0x1a1a27)
    static let ok = dyn(0x16a34a, 0x3ccf6e)
    static let bad = dyn(0xe5484d, 0xff6369)
    static let warn = dyn(0xea7c0c, 0xffa53d)
    static let aurora1 = dyn(0x5b4ff0, 0x6558f5, 0.13, 0.20)
    static let aurora2 = dyn(0x0ea5e9, 0x2696dc, 0.10, 0.12)
    static let aurora3 = dyn(0xc03df0, 0xaf46f0, 0.09, 0.13)
    static let shadow = dyn(0x141628, 0x000000, 0.12, 0.55)
    static let scrim = Color(UIColor(hex: 0x080a12, alpha: 0.45))
    static let fill = LinearGradient(colors: [dyn(0x5b4ff0, 0x6558f5), dyn(0x9a3df0, 0xa24bf0)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let bubble = LinearGradient(colors: [dyn(0xe9e7ff, 0x27265a), dyn(0xf3e6ff, 0x38245c)], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let accentLine = LinearGradient(colors: [accent, accent2], startPoint: .top, endPoint: .bottom)
    static let name = LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)
    // Code (the .hljs-* rules). 0 is plain text.
    static let code: [Color] = [0xe9e8f6, 0x85879f, 0xc9a4ff, 0x93e6b0, 0xffbd7a, 0x82caff, 0x6fe3d6, 0xffd98a, 0xc4c5da, 0xff9a9f].map { Color(UIColor(hex: $0)) }
}

extension Color {
    // CSS color-mix(in srgb, over p%, self)
    func mixed(_ over: Color, _ p: Double) -> Color { mix(with: over, by: p, in: .device) }
}

// Geist and Geist Mono at any weight, following the phone's text size.
enum Geist {
    private static var made: [String: Font] = [:]
    private static let lock = NSLock()
    private static func base(_ file: String) -> CTFontDescriptor? {
        guard let url = Bundle.main.url(forResource: file, withExtension: "ttf"),
              let all = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else { return nil }
        return all.first
    }
    private static let sans = base("Geist")
    private static let mono = base("GeistMono")

    static func scaled(_ size: CGFloat) -> CGFloat {
        min(UIFontMetrics(forTextStyle: .body).scaledValue(for: size), size * 1.4)
    }

    static func ct(_ size: CGFloat, _ weight: CGFloat, mono isMono: Bool, italic: Bool) -> CTFont? {
        guard var d = isMono ? mono : sans else { return nil }
        let wght = 0x77676874 as CFNumber // 'wght'
        d = CTFontDescriptorCreateCopyWithVariation(d, wght, weight)
        if isMono {
            // No ligatures in code, as on the website.
            let off = ["liga", "calt"].map { [kCTFontOpenTypeFeatureTag as String: $0, kCTFontOpenTypeFeatureValue as String: 0] as [String: Any] }
            d = CTFontDescriptorCreateCopyWithAttributes(d, [kCTFontFeatureSettingsAttribute as String: off] as CFDictionary)
        }
        if italic {
            var slant = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0) // Geist has no italic; browsers slant it too
            return CTFontCreateWithFontDescriptor(d, size, &slant)
        }
        return CTFontCreateWithFontDescriptor(d, size, nil)
    }

    static func font(_ size: CGFloat, _ weight: CGFloat, mono: Bool, italic: Bool) -> Font {
        let s = scaled(size)
        let key = "\(s)|\(weight)|\(mono)|\(italic)"
        lock.lock(); defer { lock.unlock() }
        if let f = made[key] { return f }
        var f: Font
        if let ct = ct(s, weight, mono: mono, italic: italic) { f = Font(ct) } else {
            f = .system(size: s, weight: weight >= 600 ? .semibold : weight >= 500 ? .medium : .regular, design: mono ? .monospaced : .default)
            if italic { f = f.italic() }
        }
        made[key] = f
        return f
    }

    static func ui(_ size: CGFloat, _ weight: CGFloat = 400, mono: Bool = false) -> UIFont {
        if let f = ct(scaled(size), weight, mono: mono, italic: false) { return f as UIFont }
        return mono ? .monospacedSystemFont(ofSize: scaled(size), weight: .regular) : .systemFont(ofSize: scaled(size))
    }
}

extension Font {
    static func g(_ size: CGFloat, _ weight: CGFloat = 400, italic: Bool = false) -> Font { Geist.font(size, weight, mono: false, italic: italic) }
    static func m(_ size: CGFloat, _ weight: CGFloat = 400, italic: Bool = false) -> Font { Geist.font(size, weight, mono: true, italic: italic) }
}

// Springs used across the app. With Reduce Motion on, things simply change.
enum Move {
    static var calm: Bool { UIAccessibility.isReduceMotionEnabled }
    static var snap: Animation? { calm ? nil : .spring(response: 0.32, dampingFraction: 0.82) }
    static var soft: Animation? { calm ? nil : .spring(response: 0.45, dampingFraction: 0.86) }
    static var pop: Animation? { calm ? nil : .spring(response: 0.36, dampingFraction: 0.68) }
    static var fade: Animation? { calm ? nil : .easeOut(duration: 0.18) }
}

enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func firm() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    static func pick() { UISelectionFeedbackGenerator().selectionChanged() }
    static func good() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warn() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
}
