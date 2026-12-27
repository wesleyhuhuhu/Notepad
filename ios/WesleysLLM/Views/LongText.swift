import SwiftUI
import UIKit

// Text that can be very long (a command's output, what the model thought), in a box that scrolls
// by itself. Only the visible part is laid out.
struct LongText: UIViewRepresentable {
    struct Part: Equatable { let text: String; var note = "" }
    let parts: [Part]
    var mono = false
    var size: CGFloat = 13
    var color: Color = C.text
    var inset = UIEdgeInsets.zero
    var limit: CGFloat = 320
    var follow = false // stay at the end while it grows

    final class Coordinator { var shown: [Part]? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false; v.isSelectable = false
        v.accessibilityIdentifier = "longText"
        v.backgroundColor = .clear
        v.textContainer.lineFragmentPadding = 0
        v.textContainerInset = inset
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return v
    }
    func updateUIView(_ v: UITextView, context: Context) {
        guard context.coordinator.shown != parts else { return }
        let first = context.coordinator.shown == nil, y = v.contentOffset.y
        let atEnd = first || y > v.contentSize.height - v.bounds.height - 30
        context.coordinator.shown = parts
        v.attributedText = made
        guard follow, atEnd else { v.contentOffset.y = first ? 0 : y; return }
        DispatchQueue.main.async { v.layoutIfNeeded(); v.contentOffset.y = max(0, v.contentSize.height - v.bounds.height) }
    }
    func sizeThatFits(_ p: ProposedViewSize, uiView v: UITextView, context: Context) -> CGSize? {
        guard let w = p.width, w.isFinite, w > 0 else { return nil }
        let long = v.textStorage.length > 9000
        return CGSize(width: w, height: long ? limit : min(limit, ceil(v.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height)))
    }
    private var made: NSAttributedString {
        let out = NSMutableAttributedString(), body = NSMutableParagraphStyle(), note = NSMutableParagraphStyle()
        body.lineSpacing = mono ? 3 : 4
        note.paragraphSpacingBefore = 6; note.paragraphSpacing = 14; note.lineBreakMode = .byTruncatingTail
        for (i, p) in parts.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n")) }
            out.append(NSAttributedString(string: p.text, attributes: [.font: Geist.ui(size, 400, mono: mono), .foregroundColor: UIColor(color), .paragraphStyle: body]))
            if !p.note.isEmpty { out.append(NSAttributedString(string: "\n" + p.note, attributes: [.font: Geist.ui(size * 0.88, 400, mono: true), .foregroundColor: UIColor(C.faint), .paragraphStyle: note])) }
        }
        return out
    }
}
