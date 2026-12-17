import AppKit
import ImageIO
import LyricsCore

/// Finds the playing song's cover and picks the edge light's colours from it: the player's own
/// artwork first (Music hands over the image, Spotify a link to it), then Apple's iTunes Search.
/// Colours are kept per album while Marble runs; covers themselves are never saved.
final class CoverArt {
    private let runner = AppleScriptRunner.shared
    private let http = URLSessionHTTPClient()
    private lazy var search = CoverSearch(http: http)
    private var cache: [String: [RGB]] = [:]
    /// The last few covers, for the motions that show the picture.
    private var images: [String: CGImage] = [:]
    private var task: Task<Void, Never>?

    private enum Found {
        case image(CGImage)
        /// Nothing to find (no artwork, no match): worth remembering.
        case none
        /// Couldn't ask (offline, player busy): try again next time.
        case failed
    }

    static func key(_ t: TrackInfo) -> String {
        t.album.isEmpty ? TrackInfo.key(artist: t.artist, title: t.title) : TrackInfo.key(artist: t.artist, title: "album " + t.album)
    }

    /// Calls `done` on the main thread with the cover's colours ([] for a black-and-white cover
    /// or when there's none) and the picture (nil when there's none). `askPlayer` is false
    /// without Automation access.
    func colors(for track: TrackInfo, player: PlayerKind, askPlayer: Bool, done: @escaping ([RGB], CGImage?) -> Void) {
        cancel()
        let key = Self.key(track)
        if let known = cache[key] {
            done(known, images[key])
            return
        }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await self.find(track, player: player, askPlayer: askPlayer)
            if Task.isCancelled { return }
            let colors: [RGB]
            var picture: CGImage?
            switch found {
            case .image(let image):
                colors = Self.colors(of: image)
                picture = image
                if self.images.count >= 4 { self.images.removeAll() }
                self.images[key] = image
            case .none, .failed: colors = []
            }
            if case .failed = found {} else { self.cache[key] = colors }
            done(colors, picture)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    private func find(_ track: TrackInfo, player: PlayerKind, askPlayer: Bool) async -> Found {
        if askPlayer, let image = await fromPlayer(player) { return .image(image) }
        guard !track.artist.isEmpty else { return .none }
        do {
            guard let url = try await search.artworkURL(artist: track.artist, album: track.album, title: track.title) else {
                return .none
            }
            return await download(url).map(Found.image) ?? .failed
        } catch {
            return .failed
        }
    }

    private func fromPlayer(_ player: PlayerKind) async -> CGImage? {
        let runner = self.runner
        let result = await withCheckedContinuation { (c: CheckedContinuation<Result<NSAppleEventDescriptor, NowPlayingError>, Never>) in
            runner.queue.async { c.resume(returning: runner.run(PlayerScripts.artwork(player))) }
        }
        guard case .success(let d) = result else { return nil }
        switch player {
        case .music:
            return Self.decode(d.data)
        case .spotify:
            guard let s = d.stringValue, let url = URL(string: s), url.scheme == "https" else { return nil }
            return await download(url)
        }
    }

    private func download(_ url: URL) async -> CGImage? {
        guard url.scheme == "https" else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Marble/1.0 (macOS live wallpaper)", forHTTPHeaderField: "User-Agent")
        guard let (data, status) = try? await http.get(request), status == 200 else { return nil }
        return Self.decode(data)
    }

    /// A small copy of the image (JPEG, PNG, …), enough to read its colours and to show in a
    /// clock face or a poster.
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 512]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    static func colors(of image: CGImage) -> [RGB] {
        let w = 64, h = 64
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? CoverColors.pick(rgba: px, width: w, height: h) : []
    }
}
