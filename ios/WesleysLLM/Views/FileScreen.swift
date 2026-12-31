import PDFKit
import QuickLook
import SwiftUI
import WebKit

// Files on the PC that a reply links to. A link to one is pcfile:… with the path as the reply has it
// (Resources/web/render.js); the bridge sends it if it's in the conversation's own folder.
struct PCFile: Sendable {
    let name: String, data: Data

    static let scheme = "pcfile:"
    static func path(_ link: String) -> String? { link.hasPrefix(scheme) ? String(link.dropFirst(scheme.count)).removingPercentEncoding : nil }

    @MainActor static func get(_ path: String, chat id: String?, quiet: Bool = false) async throws -> PCFile {
        guard let id else { throw ApiError(message: "This conversation has no project folder to open files from.") }
        return try await Store.shared.api.file("/api/chats/\(id)/file?path=\(Store.q(path))", quiet: quiet)
    }
    // Any kind of picture, drawings (SVG) too.
    @MainActor var picture: UIImage? {
        get async {
            if name.lowercased().hasSuffix(".svg") { return await Self.draw(data) }
            guard let i = UIImage(data: data) else { return nil }
            return await i.byPreparingForDisplay() ?? i
        }
    }
    // iOS doesn't read SVG files itself, so a small web page that's never seen draws them. As a picture in it
    // the file can't run anything or load anything from elsewhere.
    @MainActor private static func draw(_ svg: Data) async -> UIImage? {
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        w.isUserInteractionEnabled = false; w.accessibilityElementsHidden = true
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.insertSubview(w, at: 0) // behind the app
        defer { w.removeFromSuperview() }
        let js = """
        const i = new Image();
        await new Promise((yes, no) => { i.onload = yes; i.onerror = () => no(new Error('unreadable')); i.src = 'data:image/svg+xml;base64,' + svg; });
        const w = i.naturalWidth || 1200, h = i.naturalHeight || 800, s = 2400 / Math.max(w, h), c = document.createElement('canvas');
        c.width = Math.max(1, Math.round(w * s)); c.height = Math.max(1, Math.round(h * s));
        c.getContext('2d').drawImage(i, 0, 0, c.width, c.height);
        return [c.toDataURL('image/png').split(',')[1], s];
        """
        guard let r = try? await w.callAsyncJavaScript(js, arguments: ["svg": svg.base64EncodedString()], contentWorld: .page) as? [Any], r.count == 2,
              let s = r[0] as? String, let scale = (r[1] as? NSNumber)?.doubleValue, let d = Data(base64Encoded: s) else { return nil }
        return UIImage(data: d, scale: scale)
    }
    // On this phone with its own name, for the share sheet and Quick Look. Only the latest one stays.
    func saved() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("opened", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let u = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
        return (try? data.write(to: u)) == nil ? nil : u
    }
}

// What a tapped link opens: pictures on the whole screen, everything else in a sheet.
@MainActor enum Files {
    static func open(_ path: String) {
        Haptic.tap()
        let chat = Store.shared.chat?.id
        let plain = path.replacingOccurrences(of: #"([:#]L?\d+([-:]L?\d+)?|[?#][^\\/]*)$"#, with: "", options: .regularExpression)
        let name = plain.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? plain
        if name.range(of: #"\.(png|jpe?g|gif|webp|avif|heic|bmp|ico|svg)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return PictureScreen.open(name) {
                let f = try await PCFile.get(path, chat: chat)
                guard let i = await f.picture else { throw ApiError(message: "This picture can't be shown here.") }
                return (i, f)
            }
        }
        let c = UIHostingController(rootView: FileSheet(name: name) { try await PCFile.get(path, chat: chat) })
        c.overrideUserInterfaceStyle = Store.shared.theme == "light" ? .light : Store.shared.theme == "dark" ? .dark : .unspecified
        c.view.backgroundColor = UIColor(C.panel)
        Selecting.present(c)
    }
}

struct FileSheet: View {
    let name: String
    let get: () async throws -> PCFile
    @Environment(\.dismiss) private var dismiss
    @State private var file: PCFile?
    @State private var shown = Shown.wait
    @State private var notes = BodyModel(ours: false)
    private enum Shown { case wait, code(String, String), notes(String), pdf(PDFDocument), look(URL), words(String) }
    private static let most = 100_000 // characters

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: file?.name ?? name).font(.g(16, 600)).foregroundStyle(C.text).lineLimit(1).truncationMode(.middle).accessibilityIdentifier("fileName")
                    if let file { Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file)).font(.g(12)).foregroundStyle(C.muted) }
                }
                Spacer(minLength: 8)
                Button("Share") { Haptic.tap(); if let u = file?.saved() { Selecting.present(UIActivityViewController(activityItems: [u], applicationActivities: nil)) } }
                    .font(.g(15, 550)).disabled(file == nil).accessibilityIdentifier("fileShare")
                Button("Done") { Haptic.tap(); dismiss() }.font(.g(15, 650)).padding(.leading, 8).accessibilityIdentifier("fileDone")
            }
            .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 12)
            Rectangle().fill(C.border).frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(C.panel.ignoresSafeArea())
        .tint(C.accent)
        .environment(Store.shared)
        .environment(\.openURL, .files)
        .task { await load() }
    }
    @ViewBuilder private var content: some View {
        switch shown {
        case .wait: Spinner(size: 24).accessibilityLabel("Opening")
        case .words(let t): Text(verbatim: t).font(.g(15)).foregroundStyle(C.muted).lineSpacing(4).multilineTextAlignment(.center).padding(32).accessibilityIdentifier("fileWords")
        case .pdf(let d): PDFPages(doc: d).ignoresSafeArea(edges: .bottom)
        case .look(let u): LookView(url: u).ignoresSafeArea(edges: .bottom)
        case .code(let t, let lang):
            ScrollView { VStack(alignment: .leading, spacing: 14) { CodeBlock(code: t, lang: lang, file: "", live: false); more(t) }.padding(14) }.accessibilityIdentifier("fileCode")
        case .notes(let t):
            ScrollView { VStack(alignment: .leading, spacing: 14) { MarkdownBody(model: notes, text: t); more(t) }.padding(18) }.accessibilityIdentifier("fileNotes")
        }
    }
    @ViewBuilder private func more(_ t: String) -> some View {
        if t.utf8.count < (file?.data.count ?? 0) - 4, t.count >= Self.most { Text("Only the beginning is shown. Share the file to get all of it.").font(.g(13)).foregroundStyle(C.muted) }
    }
    private func load() async {
        guard file == nil else { return }
        do {
            let f = try await get()
            file = f
            withAnimation(Move.fade) { shown = Self.look(at: f) }
        } catch { withAnimation(Move.fade) { shown = .words(Api.friendly(error).message) } }
    }
    private static func look(at f: PCFile) -> Shown {
        if f.data.isEmpty { return .words("This file is empty.") }
        if f.name.lowercased().hasSuffix(".pdf"), let d = PDFDocument(data: f.data), !d.isLocked { return .pdf(d) }
        let head = f.data.prefix(most * 4), wide = head.starts(with: [0xFF, 0xFE])
        if wide || !head.prefix(8000).contains(0) {
            let all = wide ? String(data: head.count % 2 == 0 ? head : head.dropLast(), encoding: .utf16) ?? "" : String(decoding: head, as: UTF8.self)
            let t = String(all.prefix(most)).replacingOccurrences(of: "\r\n", with: "\n")
            let ext = (f.name as NSString).pathExtension.lowercased()
            return ["md", "markdown"].contains(ext) ? .notes(t) : .code(t.hasSuffix("\n") ? String(t.dropLast()) : t, ext)
        }
        if let u = f.saved(), QLPreviewController.canPreview(u as NSURL) { return .look(u) }
        return .words("This kind of file can't be shown here. Share it to open it in another app.")
    }
}

extension OpenURLAction {
    // Links to files on the PC open here, all others as usual.
    @MainActor static let files = OpenURLAction { u in
        guard let p = PCFile.path(u.absoluteString) else { return .systemAction }
        Files.open(p)
        return .handled
    }
}

struct PDFPages: UIViewRepresentable {
    let doc: PDFDocument
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true; v.displayMode = .singlePageContinuous; v.backgroundColor = UIColor(C.panel)
        v.document = doc
        v.accessibilityIdentifier = "filePages"
        return v
    }
    func updateUIView(_ v: PDFView, context: Context) {}
}

// Word, Excel, sound, film: what iOS can show by itself.
struct LookView: UIViewControllerRepresentable {
    let url: URL
    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in c: QLPreviewController) -> Int { 1 }
        func previewController(_ c: QLPreviewController, previewItemAt i: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Source { Source(url: url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let c = QLPreviewController()
        c.dataSource = context.coordinator
        c.view.accessibilityIdentifier = "fileLook"
        return c
    }
    func updateUIViewController(_ c: QLPreviewController, context: Context) {}
}
