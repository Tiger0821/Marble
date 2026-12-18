import AppKit
import SwiftUI
import SongPickCore

/// One showing of the globe on the wallpaper: where it spins from and to, and when it started.
struct GlobeShow {
    var start: Date
    var spin: Globe.Spin
    var row: Int
    var beats: Beats

    /// When each part happens, in seconds from the start.
    struct Beats {
        /// The veil and the globe fade in (0: already there, taking over from the picker).
        var fadeIn = 0.7
        /// The spin ends on the country.
        var landed = 3.6
        /// The dive into the country starts (the song starts here).
        var zoom = 4.6
        /// The dive ends.
        var zoomEnd = 6.1
        /// Everything fades away from here...
        var fadeOut = 5.5
        /// ...until here.
        var end = 6.6

        /// A random country: twice round.
        static let spin = Beats()
        /// A country clicked on the picker: a short turn to it.
        static let chosen = Beats(fadeIn: 0, landed: 1.1, zoom: 2.0, zoomEnd: 3.5, fadeOut: 2.9, end: 4.0)
        /// Shorter and without the dive.
        static let reduced = Beats(fadeIn: 0.4, landed: 1.2, zoom: 2.2, zoomEnd: 2.2, fadeOut: 2.2, end: 2.9)
    }

    func frame(at t: Double) -> GlobeFrame {
        let b = beats
        let map = WorldMap.shared
        var f = GlobeFrame(view: spin.at(GlobeFrame.clamp(t / b.landed)))
        let appear = b.fadeIn > 0 ? GlobeFrame.smooth(t / b.fadeIn) : 1
        f.alpha = appear * (1 - GlobeFrame.smooth((t - b.fadeOut) / (b.end - b.fadeOut)))
        f.scale = 0.9 + 0.1 * appear
        let dive = b.zoomEnd > b.zoom ? GlobeFrame.clamp((t - b.zoom) / (b.zoomEnd - b.zoom)) : 0
        f.zoom = 1 + 9 * pow(dive, 2.4)
        f.glowBlur = 5 + 10 * dive
        f.others = 1 - GlobeFrame.smooth((t - b.zoom) / 0.9)
        f.lit = GlobeFrame.smooth((t - (b.landed - 0.5)) / 0.6)
        f.target = row
        f.pinDrop = GlobeFrame.smooth((t - b.landed + 0.15) / 0.45)
        f.ring = GlobeFrame.clamp((t - b.landed - 0.25) / 0.9)
        if t < b.landed {
            let passing = f.view.unproject(x: 0, y: 0).flatMap(map.country(at:))
            f.bright = passing
            f.header = "SPINNING THE GLOBE"
            f.title = passing.map { SongPickSettings.countryName(map.countries[$0].code) }
            f.labelAlpha = 0.55 * (b.fadeIn > 0 ? GlobeFrame.smooth((t - 0.3) / 0.4) : 1)
        } else {
            f.title = SongPickSettings.countryName(map.countries[row].code)
            f.titleSize = 48
            f.titleWeight = .semibold
            f.sub = "TOP 100 ON APPLE MUSIC"
            f.subCaps = true
            f.labelAlpha = GlobeFrame.smooth((t - b.landed) / 0.35) * (1 - GlobeFrame.smooth((t - b.zoom - 0.3) / 0.6))
            f.labelGrow = 1 + 0.12 * dive
        }
        return f
    }
}

/// Where the globe sits on the screen: the same for the show and the picker, so one can take
/// over from the other without a jump.
enum GlobeLayout {
    static func centre(_ size: CGSize) -> CGPoint { CGPoint(x: size.width / 2, y: size.height * 0.45) }
    static func radius(_ size: CGSize) -> Double { 0.31 * Double(min(size.width, size.height)) }
    static func labelY(_ size: CGSize) -> Double { Double(centre(size).y) + radius(size) + 0.09 * Double(min(size.width, size.height)) }
}

/// What one frame of the globe on the wallpaper shows.
struct GlobeFrame {
    var view: Globe.View
    /// Everything's opacity.
    var alpha = 1.0
    /// The ball's size (it grows a little as it fades in).
    var scale = 1.0
    /// Diving into the country.
    var zoom = 1.0
    var glowBlur = 5.0
    /// Everything but the country it landed on.
    var others = 1.0
    /// How lit the country it landed on is.
    var lit = 0.0
    var target: Int?
    /// A country brightened: passing the middle, or pointed at.
    var bright: Int?
    /// The pin falling onto the target (0…1), and the ring spreading from it.
    var pinDrop = 0.0
    var ring = 0.0
    var header: String?
    var title: String?
    var titleSize = 26.0
    var titleWeight: Font.Weight = .medium
    var sub: String?
    var subCaps = false
    var labelAlpha = 0.0
    var labelGrow = 1.0

    static func clamp(_ x: Double) -> Double { x.isNaN ? 0 : min(1, max(0, x)) }
    static func smooth(_ x: Double) -> Double { let u = clamp(x); return u * u * (3 - 2 * u) }

    func draw(_ ctx: GraphicsContext, size: CGSize) {
        guard alpha > 0.001 else { return }
        let W = Double(size.width), H = Double(size.height)
        let c0 = GlobeLayout.centre(size)
        let cx = Double(c0.x), cy = Double(c0.y)
        let R = GlobeLayout.radius(size) * scale * zoom
        let dots = GlobeDots.shared
        let map = WorldMap.shared

        // The veil over the wallpaper.
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [Color(white: 0.07).opacity(0.94 * alpha), Color.black.opacity(0.97 * alpha)]),
            center: c0, startRadius: 0, endRadius: max(W, H) * 0.7))

        // The ball.
        let sphere = CGRect(x: cx - R, y: cy - R, width: 2 * R, height: 2 * R)
        ctx.fill(Path(ellipseIn: sphere), with: .radialGradient(
            Gradient(colors: [Color(white: 0.17), Color(white: 0.06), Color(white: 0.02)].map { $0.opacity(alpha * others) }),
            center: CGPoint(x: cx - 0.35 * R, y: cy - 0.4 * R), startRadius: 0, endRadius: 1.5 * R))

        let spacing = Globe.spacing * R
        func onScreen(_ x: Double, _ y: Double, _ r: Double) -> Bool { x > -r && x < W + r && y > -r && y < H + r }

        if others > 0.01 {
            var sea = Path()
            let s = spacing * 0.16
            for p in dots.sea {
                let v = view.project(p)
                guard v.z > 0.08 else { continue }
                let x = cx + v.x * R, y = cy - v.y * R
                guard onScreen(x, y, s) else { continue }
                sea.addEllipse(in: CGRect(x: x - s, y: y - s, width: 2 * s, height: 2 * s))
            }
            ctx.fill(sea, with: .color(.white.opacity(0.08 * alpha * others)))
        }

        // Land in four kinds (no chart, chart, brightened, the target) by depth. Diving in, the
        // dots grow slower than the globe: the country spreads out as points of light.
        var paths = [Path](repeating: Path(), count: 12)
        let dot = spacing * 0.31 / zoom * pow(zoom, 0.45)
        for (k, p) in dots.land.enumerated() {
            let v = view.project(p)
            guard v.z > 0 else { continue }
            let c = dots.landCountry[k]
            let kind = c == target && lit > 0 ? 3 : c == bright ? 2 : dots.hasChart[c] ? 1 : 0
            if kind < 3 && others < 0.01 { continue }
            let r = dot * (0.55 + 0.45 * v.z) * (kind == 3 ? 1 + 0.35 * lit : kind == 2 ? 1.25 : 1)
            let x = cx + v.x * R, y = cy - v.y * R
            guard onScreen(x, y, r) else { continue }
            paths[kind * 3 + min(2, Int(v.z * 3))].addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        let shade: [[Double]] = [[0.08, 0.14, 0.2], [0.28, 0.5, 0.72], [0.5, 0.75, 0.95], [0.85, 0.95, 1]]
        if paths[9...11].contains(where: { !$0.isEmpty }) {
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: glowBlur))
                for i in 9...11 { g.fill(paths[i], with: .color(.white.opacity(0.55 * lit * alpha))) }
            }
        }
        for kind in 0..<4 {
            let fade = kind == 3 ? alpha : alpha * others
            for d in 0..<3 where !paths[kind * 3 + d].isEmpty {
                let base = shade[kind][d]
                let mix = kind == 3 ? lit : 0
                ctx.fill(paths[kind * 3 + d], with: .color(.white.opacity((base + (1 - base) * mix) * fade)))
            }
        }

        // Small places (Hong Kong, Singapore…): a ring each.
        if others > 0.01 {
            for m in map.markers {
                let cm = map.countries[m]
                let v = view.project(Globe.point(lat: cm.lat, lon: cm.lon))
                guard v.z > 0.05 else { continue }
                let kind = m == target && lit > 0 ? 3 : m == bright ? 2 : cm.chart ? 1 : 0
                let r = 3.2 * (0.6 + 0.4 * v.z) * (kind >= 2 ? 1.3 : 1)
                ctx.stroke(Path(ellipseIn: CGRect(x: cx + v.x * R - r, y: cy - v.y * R - r, width: 2 * r, height: 2 * r)),
                           with: .color(.white.opacity(shade[kind][2] * alpha * others)), lineWidth: 1.2)
            }
        }

        // The rim.
        ctx.stroke(Path(ellipseIn: sphere), with: .linearGradient(
            Gradient(colors: [.white.opacity(0.3 * alpha * others), .white.opacity(0.04 * alpha * others)]),
            startPoint: CGPoint(x: cx - R, y: cy - R), endPoint: CGPoint(x: cx + R, y: cy + R)), lineWidth: 1)

        // The pin, dropping onto the target, and a ring spreading from where it lands.
        if let target {
            let c = map.countries[target]
            let pv = view.project(Globe.point(lat: c.lat, lon: c.lon))
            let pinAlpha = pinDrop * alpha * others
            if pinAlpha > 0.01 && pv.z > 0.1 {
                let x = cx + pv.x * R, y = cy - pv.y * R
                let fall = 28 * (1 - pinDrop)
                var stem = Path()
                stem.move(to: CGPoint(x: x, y: y - fall))
                stem.addLine(to: CGPoint(x: x, y: y - 24 - fall))
                ctx.stroke(stem, with: .color(.white.opacity(0.9 * pinAlpha)), lineWidth: 1.5)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 5.5, y: y - 35 - fall, width: 11, height: 11)), with: .color(.white.opacity(pinAlpha)))
                if ring > 0 && ring < 1 {
                    let rr = 6 + 40 * ring
                    ctx.stroke(Path(ellipseIn: CGRect(x: x - rr, y: y - rr * 0.55, width: 2 * rr, height: 1.1 * rr)),
                               with: .color(.white.opacity((1 - ring) * 0.6 * alpha)), lineWidth: 1.2)
                }
            }
        }

        // Under the globe.
        let a = labelAlpha * alpha
        guard a > 0.01 else { return }
        let y = GlobeLayout.labelY(size)
        if let header {
            ctx.draw(Text(header).font(.system(size: 11, weight: .semibold)).tracking(3)
                        .foregroundColor(.white.opacity(0.6 * a)), at: CGPoint(x: cx, y: y - 28))
        }
        if let title {
            ctx.draw(Text(title).font(.system(size: titleSize * labelGrow, weight: titleWeight))
                        .foregroundColor(.white.opacity(a)), at: CGPoint(x: cx, y: y + 8))
        }
        if let sub {
            let text = subCaps ? Text(sub).font(.system(size: 12, weight: .semibold)).tracking(3.5)
                               : Text(sub).font(.system(size: 14))
            ctx.draw(text.foregroundColor(.white.opacity((subCaps ? 0.55 : 0.6) * a)),
                     at: CGPoint(x: cx, y: y + (titleSize > 30 ? 50 : 40) * labelGrow))
        }
    }
}

/// The globe on the wallpaper: fades in over the bust (or takes over from the picker), spins to
/// a country (the name under it flicking through the countries passing the middle), lights it up,
/// dives into it and fades away as its song starts.
@MainActor
final class WallpaperGlobe {
    private var host: NSView?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var diving = true
    private(set) var running = false
    /// Where the last showing stopped; the next one starts from there.
    private var facing = Globe.View(lat: 20, lon: 0)

    /// Shows the globe over `container` (the main screen's wallpaper) spinning to `row`. From the
    /// picker: `from` is where it faces, `chosen` a country clicked (a short turn), not a random one.
    func run(in container: NSView, to row: Int, from: Globe.View? = nil, chosen: Bool = false) {
        let c = WorldMap.shared.countries[row]
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var beats: GlobeShow.Beats = reduce ? .reduced : chosen ? .chosen : .spin
        if from != nil { beats.fadeIn = 0 }
        let spin = Globe.Spin(from: from ?? facing, to: Globe.View.facing(lat: c.lat, lon: c.lon), turns: reduce || chosen ? 0 : 2)
        let show = GlobeShow(start: Date(), spin: spin, row: row, beats: beats)
        facing = spin.at(1)
        host?.removeFromSuperview()
        let v = NSHostingView(rootView: WallpaperGlobeView(show: show))
        v.sizingOptions = []
        v.frame = container.bounds
        v.autoresizingMask = [.width, .height]
        container.addSubview(v)     // above the bust, the edge light and the lyrics
        host = v
        running = true
        diving = false
        DispatchQueue.main.asyncAfter(deadline: .now() + beats.zoom) { [weak self] in self?.dive() }
        DispatchQueue.main.asyncAfter(deadline: .now() + beats.end + 0.1) { [weak self, weak v] in
            guard let self, let v, self.host === v else { return }
            v.removeFromSuperview()
            self.host = nil
            self.running = false
        }
    }

    /// Returns once the globe starts diving into the country (at once when it isn't showing).
    func untilDive() async {
        if diving { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func dive() {
        diving = true
        let w = waiters
        waiters = []
        w.forEach { $0.resume() }
    }
}

struct WallpaperGlobeView: View {
    let show: GlobeShow

    var body: some View {
        TimelineView(.animation) { tl in
            Canvas { ctx, size in
                show.frame(at: tl.date.timeIntervalSince(show.start)).draw(ctx, size: size)
            }
        }
        .allowsHitTesting(false)
    }
}
