import Foundation

/// An sRGB colour, 0…1 per channel.
public struct RGB: Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Hue 0..<1, saturation and value 0…1.
    public init(h: Double, s: Double, v: Double) {
        let h6 = (h - h.rounded(.down)) * 6
        let c = v * s
        let x = c * (1 - abs(h6.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch Int(h6) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        let m = v - c
        self.init(r + m, g + m, b + m)
    }

    /// "#RRGGBB" or "RRGGBB".
    public init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    public var hex: String {
        func byte(_ x: Double) -> Int { Int((min(1, max(0, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    /// Hue 0..<1 (0 for greys), saturation, value.
    public var hsv: (h: Double, s: Double, v: Double) {
        let hi = max(r, g, b), lo = min(r, g, b), c = hi - lo
        guard c > 0 else { return (0, 0, hi) }
        var h: Double
        if hi == r { h = ((g - b) / c).truncatingRemainder(dividingBy: 6) }
        else if hi == g { h = (b - r) / c + 2 }
        else { h = (r - g) / c + 4 }
        h /= 6
        if h < 0 { h += 1 }
        return (h, c / hi, hi)
    }
}

/// Picks the edge light's colours from a cover: its most vivid, clearly different hues,
/// largest first, brightened so they read as light on a dark screen.
public enum CoverColors {
    /// Hue buckets of 15°.
    static let bins = 24
    /// Picked hues are at least this many buckets (45°) apart.
    static let separation = 3

    /// `rgba`: 8-bit RGBA rows, `width × height`. Returns at most `count` colours, or none when
    /// the cover is black and white (or nearly: a tiny coloured speck doesn't count).
    public static func pick(rgba: [UInt8], width: Int, height: Int, count: Int = 3) -> [RGB] {
        guard width > 0, height > 0, rgba.count >= width * height * 4, count > 0 else { return [] }
        // About 64 × 64 samples, whatever the size.
        let step = max(1, Int((Double(width * height) / 4096).squareRoot()))
        var weight = [Double](repeating: 0, count: bins)
        var sum = [RGB](repeating: RGB(0, 0, 0), count: bins)
        var samples = 0.0
        var y = step / 2
        while y < height {
            var x = step / 2
            while x < width {
                let i = (y * width + x) * 4
                x += step
                guard rgba[i + 3] >= 128 else { continue }
                samples += 1
                let c = RGB(Double(rgba[i]) / 255, Double(rgba[i + 1]) / 255, Double(rgba[i + 2]) / 255)
                let (h, s, v) = c.hsv
                // Chroma: greys, near-blacks and washed-out pixels hardly count.
                let chroma = s * v
                guard chroma >= 0.12 else { continue }
                let k = min(bins - 1, Int(h * Double(bins)))
                weight[k] += chroma
                sum[k].r += c.r * chroma
                sum[k].g += c.g * chroma
                sum[k].b += c.b * chroma
            }
            y += step
        }
        let vivid = weight.reduce(0, +)
        guard samples > 0, vivid >= 0.01 * samples else { return [] }

        // Each bucket with half of its neighbours, so a hue split across two buckets still wins.
        func around(_ k: Int) -> [(Int, Double)] {
            [((k + bins - 1) % bins, 0.5), (k, 1), ((k + 1) % bins, 0.5)]
        }
        let score = (0..<bins).map { k in around(k).reduce(0) { $0 + weight[$1.0] * $1.1 } }
        var picked: [Int] = []
        for k in (0..<bins).sorted(by: { score[$0] > score[$1] }) {
            guard picked.count < count, score[k] > 0 else { break }
            // A minor tint (under an eighth of the main hue) isn't a colour of its own.
            if let first = picked.first, score[k] < score[first] / 8 { break }
            let far = picked.allSatisfy { p in
                let d = abs(p - k)
                return min(d, bins - d) >= separation
            }
            if far { picked.append(k) }
        }
        return picked.map { k in
            var w = 0.0
            var c = RGB(0, 0, 0)
            for (j, f) in around(k) {
                w += weight[j] * f
                c.r += sum[j].r * f
                c.g += sum[j].g * f
                c.b += sum[j].b * f
            }
            let mean = RGB(c.r / w, c.g / w, c.b / w)
            return glow(mean)
        }
    }

    /// The same hue, more saturated and bright enough to glow.
    static func glow(_ c: RGB) -> RGB {
        let (h, s, v) = c.hsv
        return RGB(h: h, s: 0.55 + 0.45 * s, v: 0.8 + 0.2 * v)
    }
}

/// Finds a cover through Apple's free iTunes Search API (no key), for songs whose player
/// doesn't hand over its artwork. Sends only the artist and the album (or, without an album,
/// the title).
public struct CoverSearch: Sendable {
    public static let base = URL(string: "https://itunes.apple.com/search")!
    private let http: HTTPClient

    public init(http: HTTPClient = URLSessionHTTPClient()) {
        self.http = http
    }

    public static func url(artist: String, album: String, title: String) -> URL {
        let byAlbum = !album.isEmpty
        let items = [("term", "\(artist) \(byAlbum ? album : title)"), ("media", "music"),
                     ("entity", byAlbum ? "album" : "song"), ("limit", "5")]
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.percentEncodedQuery = items.map { "\($0.0)=\(LRCLIBClient.encode($0.1))" }.joined(separator: "&")
        return c.url!
    }

    /// The artwork of the first result by the same artist, `size` pixels square; nil when no
    /// result is by that artist (a wrong cover is worse than none).
    public static func artworkURL(in json: Data, artist: String, size: Int = 300) -> URL? {
        struct Response: Decodable {
            struct Item: Decodable {
                var artistName: String?
                var artworkUrl100: String?
            }
            var results: [Item]
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: json) else { return nil }
        func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        let want = fold(artist)
        guard !want.isEmpty else { return nil }
        for item in r.results {
            guard let name = item.artistName.map(fold), !name.isEmpty, name.contains(want) || want.contains(name),
                  let link = item.artworkUrl100 else { continue }
            return URL(string: link.replacingOccurrences(of: "100x100bb", with: "\(size)x\(size)bb"))
        }
        return nil
    }

    /// The cover's link, or nil when the search finds nothing by this artist.
    public func artworkURL(artist: String, album: String, title: String) async throws -> URL? {
        var request = URLRequest(url: Self.url(artist: artist, album: album, title: title))
        request.setValue("Marble/1.0 (macOS live wallpaper)", forHTTPHeaderField: "User-Agent")
        let (data, status) = try await http.get(request)
        guard status == 200 else { throw LRCLIBError.http(status) }
        return Self.artworkURL(in: data, artist: artist)
    }
}

extension CoverColors {
    /// The colour for the word being sung: the most vivid of the cover's colours, lightened (on a
    /// dark background) or darkened (on a light one) until it reads. Nil for a grey cover.
    public static func accent(_ colors: [RGB], darkBackground: Bool) -> RGB? {
        guard let best = colors.max(by: { $0.hsv.s * $0.hsv.v < $1.hsv.s * $1.hsv.v }), best.hsv.s >= 0.2 else { return nil }
        return readable(best, darkBackground: darkBackground)
    }

    /// Lightens a colour (on a dark background) or darkens it (on a light one) until it reads.
    public static func readable(_ c: RGB, darkBackground: Bool) -> RGB {
        var out = c
        for k in stride(from: 0.0, through: 1.0, by: 0.05) {
            out = darkBackground
                ? RGB(c.r + (1 - c.r) * k, c.g + (1 - c.g) * k, c.b + (1 - c.b) * k)
                : RGB(c.r * (1 - k), c.g * (1 - k), c.b * (1 - k))
            if darkBackground ? out.luma >= 0.5 : out.luma <= 0.35 { break }
        }
        return out
    }
}

extension RGB {
    /// Rough perceived lightness, 0…1.
    public var luma: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}
