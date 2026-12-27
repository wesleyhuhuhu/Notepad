import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

// Something waiting beside the message box. Pictures are shrunk before sending (fewer tokens, faster
// upload), and a video becomes a handful of still frames, with the website's sizes and limits.
@MainActor @Observable final class Pending: Identifiable {
    let id = UUID()
    let kind: String, name: String
    var loading = true
    var error: String?
    var thumb: UIImage?
    var images: [Data] = []
    var note: String?
    var data: Data?
    init(kind: String, name: String) { self.kind = kind; self.name = name }
    // From a message that was taken out of the queue to edit it.
    convenience init(_ j: J) {
        self.init(kind: j.str("kind") ?? "image", name: j.str("name") ?? "")
        let bytes = { (s: String) -> Data? in s.split(separator: ",", maxSplits: 1).last.flatMap { Data(base64Encoded: String($0), options: .ignoreUnknownCharacters) } }
        images = j.strs("images").compactMap(bytes)
        thumb = j.str("thumb").flatMap { UIImage.fromDataURL($0) }
        note = j.str("note")
        if kind == "file" { data = bytes(j.str("data") ?? "") }
        loading = false
    }
    var badge: String { loading ? "Reading…" : error != nil ? "Error" : kind == "video" ? "▶ \(images.count) frames" : "" }
    func json(code: Bool) -> J {
        if kind == "file" { return ["kind": "file", "name": name, "data": data?.base64EncodedString() ?? ""] }
        var j: J = ["kind": kind, "name": name, "images": images.map { "data:image/jpeg;base64," + $0.base64EncodedString() }]
        if let t = thumb?.jpegData(compressionQuality: 0.7) { j["thumb"] = "data:image/jpeg;base64," + t.base64EncodedString() }
        if let note { j["note"] = note }
        return j
    }
}

enum Media {
    static let imageMax: CGFloat = 1280, frameMax: CGFloat = 768, thumbMax: CGFloat = 176
    static let maxFrames = 8, maxImages = 16, maxFile = 10 * 1024 * 1024

    static func jpeg(_ i: CGImage, max side: CGFloat, quality: CGFloat) -> (Data, UIImage)? {
        let w = CGFloat(i.width), h = CGFloat(i.height), s = min(1, side / max(w, h))
        let size = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1; f.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: f).image { c in
            UIColor.white.setFill(); c.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: i).draw(in: CGRect(origin: .zero, size: size))
        }
        return img.jpegData(compressionQuality: quality).map { ($0, img) }
    }
    static func picture(_ d: Data) throws -> (Data, UIImage) {
        guard let src = CGImageSourceCreateWithData(d as CFData, nil),
              let i = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: imageMax] as CFDictionary),
              let big = jpeg(i, max: imageMax, quality: 0.85), let small = jpeg(i, max: thumbMax, quality: 0.7) else { throw ApiError(message: "This iPhone can't open that image format.") }
        return (big.0, small.1)
    }
    static func video(_ url: URL, name: String) async throws -> (frames: [Data], thumb: UIImage?, note: String) {
        let asset = AVURLAsset(url: url)
        guard let d = try? await asset.load(.duration).seconds, try await !asset.loadTracks(withMediaType: .video).isEmpty else { throw ApiError(message: "This iPhone can't play that video format.") }
        let dur = d.isFinite && d > 0 ? d : 0
        let n = dur > 0 ? min(maxFrames, max(1, Int(dur.rounded()))) : 1
        let times = (0..<n).map { dur > 0 ? dur * (Double($0) + 0.5) / Double(n) : 0 }
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = .init(seconds: 0.1, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = .init(seconds: 0.1, preferredTimescale: 600)
        var frames: [Data] = [], thumb: UIImage?
        for t in times {
            let i = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
            if let f = jpeg(i, max: frameMax, quality: 0.8) { frames.append(f.0) }
            if thumb == nil { thumb = jpeg(i, max: thumbMax, quality: 0.7)?.1 }
        }
        func s(_ x: Double) -> String { String(format: "%.1fs", x) }
        return (frames, thumb, "[Video \"\(name)\", \(s(dur)) long. The \(n) images below are frames from it at \(times.map(s).joined(separator: ", ")). There is no audio.]")
    }
}

extension Store {
    private var imageCount: Int { pending.reduce(0) { $0 + ($1.kind == "file" ? 0 : !$1.images.isEmpty ? $1.images.count : $1.kind == "video" ? Media.maxFrames : 1) } }
    var visionAvailable: Bool {
        guard status != nil else { return true }
        let id = !plainModel.isEmpty ? plainModel : !(status?.defaultModel ?? "").isEmpty ? status!.defaultModel : models.first { $0.loaded == true }?.id ?? ""
        return model(id)?.vision != false
    }
    var canAttach: Bool { isCode || visionAvailable }

    private func room() -> Bool {
        if imageCount < Media.maxImages { return true }
        flash("Up to \(Media.maxImages) images per message (a video counts as up to \(Media.maxFrames)).")
        return false
    }
    func add(image data: Data, name: String) {
        guard room() else { return }
        let p = Pending(kind: "image", name: name)
        withAnimation(Move.pop) { pending.append(p) }
        Task {
            do {
                let (big, small) = try await Task.detached { try Media.picture(data) }.value
                p.images = [big]; p.thumb = small
            } catch { p.error = error.localizedDescription }
            withAnimation(Move.fade) { p.loading = false }
        }
    }
    // `url` is a copy of the video this app owns; it's deleted afterwards.
    func add(video url: URL, name: String) {
        guard room() else { try? FileManager.default.removeItem(at: url); return }
        let p = Pending(kind: "video", name: name)
        withAnimation(Move.pop) { pending.append(p) }
        Task {
            do {
                let r = try await Media.video(url, name: name)
                p.images = r.frames; p.thumb = r.thumb; p.note = r.note
            } catch { p.error = (error as? ApiError)?.message ?? "Could not read this file." }
            try? FileManager.default.removeItem(at: url)
            withAnimation(Move.fade) { p.loading = false }
        }
    }
    func add(file url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: url.pathExtension), name = url.lastPathComponent
        if type?.conforms(to: .image) == true, type != .svg {
            if let d = try? Data(contentsOf: url) { add(image: d, name: name) }
            return
        }
        if type?.conforms(to: .movie) == true {
            let copy = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "." + url.pathExtension)
            if (try? FileManager.default.copyItem(at: url, to: copy)) != nil { add(video: copy, name: name) }
            return
        }
        guard isCode else { return flash("Chats take images and videos. Codepad sessions take any file.") }
        if let n = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n > Media.maxFile { return flash("\"\(name)\" is too big (up to 10 MB per file).") }
        let p = Pending(kind: "file", name: name)
        p.data = try? Data(contentsOf: url)
        if p.data == nil { p.error = "Could not read this file." }
        p.loading = false
        withAnimation(Move.pop) { pending.append(p) }
    }
    func remove(_ p: Pending) { withAnimation(Move.snap) { pending.removeAll { $0.id == p.id } } }
}
