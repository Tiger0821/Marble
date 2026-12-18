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
        /// The veil and the globe fade in.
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

        /// Shorter and without the dive.
        static let reduced = Beats(fadeIn: 0.4, landed: 1.2, zoom: 2.2, zoomEnd: 2.2, fadeOut: 2.2, end: 2.9)
    }
}

/// The globe on the wallpaper: fades in over the bust, spins to a country (the name under it
/// flicking through the countries passing the middle), lights it up, dives into it and fades
/// away as its song starts.
@MainActor
final class WallpaperGlobe {
    private var host: NSView?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var diving = true
    private(set) var running = false
    /// Where the last showing stopped; the next one starts from there.
    private var facing = Globe.View(lat: 20, lon: 0)

    /// Shows the globe over `container` (the main screen's wallpaper) spinning to `row`.
    func run(in container: NSView, to row: Int) {
        let map = WorldMap.shared
        let c = map.countries[row]
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let beats: GlobeShow.Beats = reduce ? .reduced : .init()
        let spin = Globe.Spin(from: facing, to: Globe.View.facing(lat: c.lat, lon: c.lon), turns: reduce ? 0 : 2)
        let show = GlobeShow(start: Date().addingTimeInterval(0.05), spin: spin, row: row, beats: beats)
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
                Self.draw(ctx, size: size, show: show, t: tl.date.timeIntervalSince(show.start))
            }
        }
        .allowsHitTesting(false)
    }

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func smooth(_ x: Double) -> Double { let u = clamp(x); return u * u * (3 - 2 * u) }

    static func draw(_ ctx: GraphicsContext, size: CGSize, show: GlobeShow, t: Double) {
        let b = show.beats
        let W = Double(size.width), H = Double(size.height)
        let appear = smooth(t / b.fadeIn)
        let alpha = appear * (1 - smooth((t - b.fadeOut) / (b.end - b.fadeOut)))
        guard alpha > 0.001 else { return }
        let dive = b.zoomEnd > b.zoom ? clamp((t - b.zoom) / (b.zoomEnd - b.zoom)) : 0
        let zoom = 1 + 9 * pow(dive, 2.4)
        let others = 1 - smooth((t - b.zoom) / 0.9)
        let lit = smooth((t - (b.landed - 0.5)) / 0.6)

        // The veil over the wallpaper.
        let full = Path(CGRect(origin: .zero, size: size))
        ctx.fill(full, with: .radialGradient(Gradient(colors: [Color(white: 0.07).opacity(0.94 * alpha), Color.black.opacity(0.97 * alpha)]),
                                              center: CGPoint(x: W / 2, y: H * 0.45), startRadius: 0, endRadius: max(W, H) * 0.7))

        let R0 = 0.31 * min(W, H)
        let R = R0 * (0.9 + 0.1 * appear) * zoom
        let cx = W / 2, cy = H * 0.45
        let view = show.spin.at(clamp(t / b.landed))
        let dots = GlobeDots.shared
        let map = WorldMap.shared
        let target = show.row
        let passing = t < b.landed ? view.unproject(x: 0, y: 0).flatMap(map.country(at:)) : target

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

        // Land in four kinds (no chart, chart, passing the middle, the country) by depth. Diving
        // in, the dots grow slower than the globe: the country spreads out as points of light.
        var paths = [Path](repeating: Path(), count: 12)
        let dot = spacing * 0.31 / zoom * pow(zoom, 0.45)
        for (k, p) in dots.land.enumerated() {
            let v = view.project(p)
            guard v.z > 0 else { continue }
            let c = dots.landCountry[k]
            let kind = c == target && lit > 0 ? 3 : c == passing ? 2 : dots.hasChart[c] ? 1 : 0
            if kind < 3 && others < 0.01 { continue }
            let r = dot * (0.55 + 0.45 * v.z) * (kind == 3 ? 1 + 0.35 * lit : kind == 2 ? 1.25 : 1)
            let x = cx + v.x * R, y = cy - v.y * R
            guard onScreen(x, y, r) else { continue }
            paths[kind * 3 + min(2, Int(v.z * 3))].addEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
        }
        let shade: [[Double]] = [[0.08, 0.14, 0.2], [0.28, 0.5, 0.72], [0.5, 0.75, 0.95], [0.85, 0.95, 1]]
        let glow = paths[9...11].contains { !$0.isEmpty }
        if glow {
            ctx.drawLayer { g in
                g.addFilter(.blur(radius: 5 + 10 * dive))
                for i in 9...11 { g.fill(paths[i], with: .color(.white.opacity(0.55 * lit * alpha))) }
            }
        }
        for kind in 0..<4 {
            let fade = kind == 3 ? alpha : alpha * others
            let mix = kind == 3 ? lit : 0
            for d in 0..<3 where !paths[kind * 3 + d].isEmpty {
                let base = shade[dots.hasChart[target] && kind == 3 ? 1 : kind][d]
                ctx.fill(paths[kind * 3 + d], with: .color(.white.opacity((base + (1 - base) * mix) * fade)))
            }
        }

        // The rim.
        ctx.stroke(Path(ellipseIn: sphere), with: .linearGradient(
            Gradient(colors: [.white.opacity(0.3 * alpha * others), .white.opacity(0.04 * alpha * others)]),
            startPoint: CGPoint(x: cx - R, y: cy - R), endPoint: CGPoint(x: cx + R, y: cy + R)), lineWidth: 1)

        // The pin drops on the country when the spin ends.
        let c = map.countries[target]
        let pv = view.project(Globe.point(lat: c.lat, lon: c.lon))
        let drop = smooth((t - b.landed + 0.15) / 0.45)
        let pinAlpha = drop * alpha * others
        if pinAlpha > 0.01 && pv.z > 0.1 {
            let x = cx + pv.x * R, y = cy - pv.y * R
            let fall = 28 * (1 - drop)
            var stem = Path()
            stem.move(to: CGPoint(x: x, y: y - fall))
            stem.addLine(to: CGPoint(x: x, y: y - 24 - fall))
            ctx.stroke(stem, with: .color(.white.opacity(0.9 * pinAlpha)), lineWidth: 1.5)
            ctx.fill(Path(ellipseIn: CGRect(x: x - 5.5, y: y - 35 - fall, width: 11, height: 11)), with: .color(.white.opacity(pinAlpha)))
            // A ring spreads from where it lands.
            let ring = clamp((t - b.landed - 0.25) / 0.9)
            if ring > 0 && ring < 1 {
                let rr = 6 + 40 * ring
                ctx.stroke(Path(ellipseIn: CGRect(x: x - rr, y: y - rr * 0.55, width: 2 * rr, height: 1.1 * rr)),
                           with: .color(.white.opacity((1 - ring) * 0.6 * alpha)), lineWidth: 1.2)
            }
        }

        // Under the globe: the countries flicking past, then the one it stopped on.
        let labelY = cy + R0 + 0.09 * min(W, H)
        if t < b.landed, let passing {
            let a = 0.55 * alpha * smooth((t - 0.3) / 0.4)
            ctx.draw(Text("SPINNING THE GLOBE").font(.system(size: 11, weight: .semibold)).tracking(3)
                        .foregroundColor(.white.opacity(0.6 * a)), at: CGPoint(x: cx, y: labelY - 26))
            ctx.draw(Text(SongPickSettings.countryName(map.countries[passing].code)).font(.system(size: 26, weight: .medium))
                        .foregroundColor(.white.opacity(a)), at: CGPoint(x: cx, y: labelY + 8))
        } else if t >= b.landed {
            let a = alpha * smooth((t - b.landed) / 0.35) * (1 - smooth((t - b.zoom - 0.3) / 0.6))
            let grow = 1 + 0.12 * dive
            ctx.draw(Text(SongPickSettings.countryName(c.code)).font(.system(size: 48 * grow, weight: .semibold))
                        .foregroundColor(.white.opacity(a)), at: CGPoint(x: cx, y: labelY + 8))
            ctx.draw(Text("TOP 100 ON APPLE MUSIC").font(.system(size: 12, weight: .semibold)).tracking(3.5)
                        .foregroundColor(.white.opacity(0.55 * a)), at: CGPoint(x: cx, y: labelY + 50 * grow))
        }
    }
}
