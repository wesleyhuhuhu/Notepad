// swift strip.swift video.mp4 <start time> <marks file> <out folder>
// For each "FILM <time> <name>" the tests printed: 12 frames of the recording from there on, side by side.
import AVFoundation
import AppKit
let a = CommandLine.arguments, asset = AVURLAsset(url: URL(fileURLWithPath: a[1])), start = Double(a[2])!
let g = AVAssetImageGenerator(asset: asset)
g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
g.maximumSize = CGSize(width: 300, height: 700)
for line in try String(contentsOfFile: a[3], encoding: .utf8).split(separator: "\n") {
    let p = line.split(separator: " ")
    guard p.count >= 3, let t = Double(p[1]) else { continue }
    var shots: [CGImage] = [], last: Data?
    // From the first big change on (the action itself), only frames that differ from the one before.
    func small(_ c: CGImage) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 60 * 130)
        CGContext(data: &p, width: 60, height: 130, bitsPerComponent: 8, bytesPerRow: 60, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!.draw(c, in: CGRect(x: 0, y: 0, width: 60, height: 130))
        return p
    }
    var first: [UInt8]?, begun = false
    for i in 0..<240 where shots.count < 12 {
        guard let c = try? g.copyCGImage(at: CMTime(seconds: t - start + Double(i) * 0.034, preferredTimescale: 600), actualTime: nil), let d = c.dataProvider?.data as Data? else { continue }
        let now = small(c)
        if first == nil { first = now }
        if !begun, zip(now, first!).filter({ abs(Int($0) - Int($1)) > 14 }).count > 60 * 130 / 25 { begun = true }
        if begun, d != last { shots.append(c); last = d }
    }
    guard let f = shots.first else { print("no frames for \(p[2])"); continue }
    let c = CGContext(data: nil, width: (f.width + 6) * shots.count, height: f.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (i, s) in shots.enumerated() { c.draw(s, in: CGRect(x: i * (f.width + 6), y: 0, width: s.width, height: s.height)) }
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(a[4])/film-\(p[2]).png"))
    print("film-\(p[2]): \(shots.count) frames")
}
