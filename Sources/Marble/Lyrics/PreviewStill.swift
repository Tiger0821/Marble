import AppKit

/// A still of the main screen's wallpaper as it is set now (the bust at rest, in its palette, size
/// and position), one pixel per point, for the Lyrics preview's small copy of the screen. Rendered
/// off the main thread the first time the preview shows, and again when those settings or the
/// picture change.
final class PreviewStill: ObservableObject {
    static let shared = PreviewStill()

    /// Set by the lyrics controller: the wallpaper's engine renders the still.
    weak var engine: Engine?
    @Published private(set) var image: CGImage?
    private var signature = ""
    private var wanted = false
    private let queue = DispatchQueue(label: "marble.previewStill", qos: .userInitiated)
    private var tokens: [NSObjectProtocol] = []

    private init() {
        for name in [Notification.Name.marbleSettingsChanged, .marbleReliefChanged] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.refresh()
            })
        }
    }

    /// The main screen's size, in points.
    static var screen: NSSize { NSScreen.screens.first?.frame.size ?? NSSize(width: 1512, height: 982) }

    /// The preview is showing: render the still if it's missing or out of date.
    func show() {
        wanted = true
        refresh()
    }

    /// Renders the still now, on this thread (snapshots from the command line).
    func renderNow() {
        guard let (sig, w, h) = job(), let engine else { return }
        signature = sig
        image = Self.render(engine: engine, width: w, height: h)
    }

    private func refresh() {
        guard wanted, let engine, let (sig, w, h) = job(), sig != signature else { return }
        signature = sig
        queue.async { [weak self] in
            guard let image = Self.render(engine: engine, width: w, height: h) else { return }
            DispatchQueue.main.async {
                guard let self, self.signature == sig else { return }
                self.image = image
            }
        }
    }

    /// What to render: a signature of everything the still shows, and its size in pixels.
    private func job() -> (String, Int, Int)? {
        guard let assets = engine?.assets else { return nil }
        let s = Settings.shared
        let w = Int(Self.screen.width.rounded()), h = Int(Self.screen.height.rounded())
        let sig = "\(ObjectIdentifier(assets))|\(s.paletteIndex)|\(s.sizeIndex)|\(s.positionIndex)|\(w)x\(h)"
        return (sig, w, h)
    }

    private static func render(engine: Engine, width: Int, height: Int) -> CGImage? {
        guard let still = StaticBackdrop.renderStill(engine: engine, width: width, height: height, pointScale: 1),
              let provider = CGDataProvider(data: Data(still.bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: still.w, height: still.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: still.w * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
