import AppKit
import LyricsCore

/// "Auto color from album art": reads the current Music track's artwork and picks an accent
/// for the highlight. Off by default; the wallpaper stays monochrome otherwise.
enum ArtworkColor {
    /// The artwork of Music's current track, read through AppleScript on the runner queue.
    /// Calls back on the main thread (nil when there is none or access is refused).
    static func musicArtwork(_ done: @escaping (NSImage?) -> Void) {
        let runner = AppleScriptRunner.shared
        runner.queue.async {
            let source = """
            if application id "com.apple.Music" is not running then error "not running" number -600
            with timeout of 2 seconds
                tell application id "com.apple.Music"
                    if (count of artworks of current track) is 0 then return missing value
                    return raw data of artwork 1 of current track
                end tell
            end timeout
            """
            var image: NSImage?
            if case .success(let d) = runner.run(source), d.descriptorType != typeNull, !d.data.isEmpty {
                image = NSImage(data: d.data)
            }
            DispatchQueue.main.async { done(image) }
        }
    }

    /// The most colourful hue in the image, brightened (dark wallpaper) or deepened (light one)
    /// so it reads against the background. Nil for a greyscale image.
    static func accent(from image: NSImage, darkBackground: Bool) -> NSColor? {
        let n = 24
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        let px = data.bindMemory(to: UInt8.self, capacity: n * n * 4)

        // 12 hue buckets weighted by saturation × brightness.
        var weight = [Double](repeating: 0, count: 12)
        var hueSum = [Double](repeating: 0, count: 12)
        for i in 0..<(n * n) {
            let c = NSColor(srgbRed: CGFloat(px[i * 4]) / 255, green: CGFloat(px[i * 4 + 1]) / 255,
                            blue: CGFloat(px[i * 4 + 2]) / 255, alpha: 1)
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
            c.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
            let w = Double(s * s * v)
            guard w > 0.02 else { continue }
            let b = min(11, Int(h * 12))
            weight[b] += w
            hueSum[b] += Double(h) * w
        }
        guard let best = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[best] > 1 else { return nil }
        let hue = hueSum[best] / weight[best]
        return darkBackground
            ? NSColor(hue: hue, saturation: 0.55, brightness: 1, alpha: 1)
            : NSColor(hue: hue, saturation: 0.85, brightness: 0.5, alpha: 1)
    }
}
