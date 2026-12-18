import AppKit
import SwiftUI
import SongPickCore

/// The globe's state: which way it faces and how it's moving, what's chosen and pointed at.
@MainActor
final class GlobeModel: ObservableObject {
    enum Motion {
        /// Turning slowly by itself, from `from` at `at`.
        case idle(from: Globe.View, at: Date)
        case still(Globe.View)
        case dragging(Globe.View)
        /// Let go while dragging: carries on and slows down.
        case coasting(from: Globe.View, at: Date, lat: Double, lon: Double)
        case spinning(Globe.Spin, at: Date, duration: Double)
    }

    @Published var motion: Motion
    @Published var selected: Int?
    @Published var hovered: Int?
    @Published var note: String?
    @Published var showCard = false
    /// A spin or a draw is under way: the buttons wait.
    @Published var busy = false
    let card = SongCardModel()
    var dragStart = Globe.View(lat: 0, lon: 0)
    /// Drawn without the window's blur (command-line snapshots).
    var flat = false

    let map = WorldMap.shared
    var land: [SIMD3<Double>] { GlobeDots.shared.land }
    var landCountry: [Int] { GlobeDots.shared.landCountry }
    var sea: [SIMD3<Double>] { GlobeDots.shared.sea }
    var hasChart: [Bool] { GlobeDots.shared.hasChart }

    static let idleSpeed = 6.0      // degrees a second
    static let coastDecay = 2.6

    init() {
        let world = WorldMap.shared
        let home = world.index(of: SongPickSettings.regionCode).map { world.countries[$0] }
        motion = .idle(from: Globe.View(lat: min(25, max(-10, home?.lat ?? 20)), lon: (home?.lon ?? 0) - 30), at: Date())
    }

    func view(at t: Date) -> Globe.View {
        switch motion {
        case .idle(let v, let t0):
            return Globe.View(lat: v.lat, lon: v.lon + Self.idleSpeed * t.timeIntervalSince(t0))
        case .still(let v), .dragging(let v):
            return v
        case .coasting(let v, let t0, let vLat, let vLon):
            let k = Self.coastDecay
            let f = (1 - exp(-k * max(0, t.timeIntervalSince(t0)))) / k
            return Globe.View(lat: v.lat + vLat * f, lon: v.lon + vLon * f)
        case .spinning(let spin, let t0, let d):
            return spin.at(t.timeIntervalSince(t0) / d)
        }
    }

    var animating: Bool {
        switch motion {
        case .still, .dragging: return false
        default: return true
        }
    }

    var isSpinning: Bool {
        if case .spinning = motion { return true } else { return false }
    }

    func name(_ row: Int) -> String { SongPickSettings.countryName(map.countries[row].code) }

    /// The country under a point of the globe's square (top-left origin), if any.
    func country(at location: CGPoint, side: CGFloat) -> Int? {
        let r = Double(side) / 2 * GlobeCanvas.fill
        let x = (Double(location.x) - Double(side) / 2) / r
        let y = -(Double(location.y) - Double(side) / 2) / r
        guard let p = view(at: Date()).unproject(x: x, y: y) else { return nil }
        return map.country(at: p)
    }

    /// The country facing the viewer.
    func centre(at t: Date) -> Int? {
        view(at: t).unproject(x: 0, y: 0).flatMap(map.country(at:))
    }

    func coast(lat: Double, lon: Double) {
        let from = view(at: Date())
        let t0 = Date()
        // Very slow: just stop.
        guard abs(lat) + abs(lon) > 8 else { motion = .still(from); return }
        motion = .coasting(from: from, at: t0, lat: lat, lon: lon)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self, case .coasting(_, let at, _, _) = self.motion, at == t0 else { return }
            self.motion = .still(self.view(at: Date()))
        }
    }

    /// Turns to face `row`, with `turns` extra turns first, then calls `done`.
    func spin(to row: Int, turns: Int, duration: Double, done: @escaping () -> Void) {
        let c = map.countries[row]
        let spin = Globe.Spin(from: view(at: Date()), to: Globe.View.facing(lat: c.lat * 0.85, lon: c.lon), turns: turns)
        let t0 = Date()
        motion = .spinning(spin, at: t0, duration: duration)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, case .spinning(_, let at, _) = self.motion, at == t0 else { return }
            self.motion = .still(spin.at(1))
            done()
        }
    }
}

/// The globe's dots, worked out once: land (with its country), a third of the sea, and which
/// countries have a chart.
struct GlobeDots {
    static let shared = GlobeDots()
    let land: [SIMD3<Double>]
    let landCountry: [Int]
    let sea: [SIMD3<Double>]
    let hasChart: [Bool]

    private init() {
        let world = WorldMap.shared
        land = world.dots.map(\.point)
        landCountry = world.dots.map(\.country)
        var isLand = [Bool](repeating: false, count: Globe.count)
        // The dots' lattice indices aren't kept; find land by position instead.
        for p in land {
            let i = Int(((1 - p.y) * Double(Globe.count) / 2 - 0.5).rounded())
            if i >= 0 && i < isLand.count { isLand[i] = true }
        }
        // A third of the sea, picked by a hash: every third lattice point would line up in spirals.
        sea = (0..<Globe.count).filter { i in
            var h = UInt64(i) &* 0x9E37_79B9_7F4A_7C15
            h ^= h >> 29
            return !isLand[i] && h % 3 == 0
        }.map(Globe.lattice)
        hasChart = world.countries.map(\.chart)
    }
}

/// The dotted globe: land in dots (brighter where Apple Music has a chart), the chosen country
/// lit with a pin, the one under the pointer brightened.
struct GlobeCanvas: View {
    @ObservedObject var model: GlobeModel
    let date: Date
    let side: CGFloat
    /// The globe's radius as a share of half the square.
    static let fill = 0.94

    var body: some View {
        let view = model.view(at: date)
        Canvas { ctx, size in
            Self.draw(ctx, size: size, view: view, model: model)
        }
        .frame(width: side, height: side)
    }

    static func draw(_ ctx: GraphicsContext, size: CGSize, view: Globe.View, model: GlobeModel) {
        let R = Double(min(size.width, size.height)) / 2 * fill
        let cx = Double(size.width) / 2, cy = Double(size.height) / 2
        let sphere = CGRect(x: cx - R, y: cy - R, width: 2 * R, height: 2 * R)
        ctx.fill(Path(ellipseIn: sphere), with: .radialGradient(
            Gradient(colors: [Color(white: 0.16), Color(white: 0.05), Color(white: 0.02)]),
            center: CGPoint(x: cx - 0.35 * R, y: cy - 0.4 * R), startRadius: 0, endRadius: 1.5 * R))

        let spacing = Globe.spacing * R
        var sea = Path()
        let s = spacing * 0.16
        for p in model.sea {
            let v = view.project(p)
            guard v.z > 0.08 else { continue }
            sea.addEllipse(in: CGRect(x: cx + v.x * R - s, y: cy - v.y * R - s, width: 2 * s, height: 2 * s))
        }
        ctx.fill(sea, with: .color(.white.opacity(0.08)))

        // Four kinds of land (no chart, chart, pointed at, chosen) in three depths, one path each.
        var paths = [Path](repeating: Path(), count: 12)
        let dot = spacing * 0.31
        let sel = model.selected, hov = model.hovered
        for (k, p) in model.land.enumerated() {
            let v = view.project(p)
            guard v.z > 0 else { continue }
            let c = model.landCountry[k]
            let kind = c == sel ? 3 : c == hov ? 2 : model.hasChart[c] ? 1 : 0
            let band = min(2, Int(v.z * 3))
            let r = dot * (0.55 + 0.45 * v.z) * (kind >= 2 ? 1.3 : 1)
            paths[kind * 3 + band].addEllipse(in: CGRect(x: cx + v.x * R - r, y: cy - v.y * R - r, width: 2 * r, height: 2 * r))
        }
        let alpha: [[Double]] = [[0.08, 0.14, 0.2], [0.28, 0.5, 0.72], [0.55, 0.8, 1], [0.75, 0.95, 1]]
        if !paths[9].isEmpty || !paths[10].isEmpty || !paths[11].isEmpty {
            ctx.drawLayer { glow in
                glow.addFilter(.blur(radius: 4))
                for b in 0..<3 { glow.fill(paths[9 + b], with: .color(.white.opacity(0.5))) }
            }
        }
        for kind in 0..<4 {
            for b in 0..<3 where !paths[kind * 3 + b].isEmpty {
                ctx.fill(paths[kind * 3 + b], with: .color(.white.opacity(alpha[kind][b])))
            }
        }

        // Small places: a ring each.
        for m in model.map.markers {
            let c = model.map.countries[m]
            let v = view.project(Globe.point(lat: c.lat, lon: c.lon))
            guard v.z > 0.05 else { continue }
            let kind = m == sel ? 3 : m == hov ? 2 : c.chart ? 1 : 0
            let r = 3.0 * (0.6 + 0.4 * v.z)
            ctx.stroke(Path(ellipseIn: CGRect(x: cx + v.x * R - r, y: cy - v.y * R - r, width: 2 * r, height: 2 * r)),
                       with: .color(.white.opacity(alpha[kind][2])), lineWidth: 1.2)
        }

        // The rim: a thin light edge, brighter at the top left.
        ctx.stroke(Path(ellipseIn: sphere), with: .linearGradient(
            Gradient(colors: [.white.opacity(0.28), .white.opacity(0.04)]),
            startPoint: CGPoint(x: cx - R, y: cy - R), endPoint: CGPoint(x: cx + R, y: cy + R)), lineWidth: 1)

        // The chosen country's pin and name.
        if let sel {
            let c = model.map.countries[sel]
            let v = view.project(Globe.point(lat: c.lat, lon: c.lon))
            if v.z > 0.15 {
                let x = cx + v.x * R, y = cy - v.y * R
                var stem = Path()
                stem.move(to: CGPoint(x: x, y: y))
                stem.addLine(to: CGPoint(x: x, y: y - 18))
                ctx.stroke(stem, with: .color(.white.opacity(0.9)), lineWidth: 1.2)
                ctx.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 26, width: 8, height: 8)), with: .color(.white))
                ctx.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: y - 1.6, width: 3.2, height: 3.2)), with: .color(.white))
                ctx.draw(Text(model.name(sel)).font(.system(size: 12, weight: .semibold)).foregroundColor(.white),
                         at: CGPoint(x: x, y: y - 38))
            }
        }
    }
}

/// The globe, what it's pointing at, and the two ways to choose: click, or roll the dice.
struct GlobeSectionView: View {
    @ObservedObject var model: GlobeModel
    var onRandom: () -> Void = {}
    var onDraw: () -> Void = {}
    var onChoose: (Int) -> Void = { _ in }
    var onClose: () -> Void = {}
    static let width: CGFloat = 404
    static let side: CGFloat = 340

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("DRAW FROM THE WORLD")
                    .font(.system(size: 9.5, weight: .semibold))
                    .tracking(1.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .help("Close")
            }

            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !model.animating)) { tl in
                VStack(spacing: 10) {
                    GlobeCanvas(model: model, date: tl.date, side: Self.side)
                        .contentShape(Circle())
                        .gesture(drag.exclusively(before: tap))
                        .overlay(HoverTracker { p in
                            let row = p.flatMap { model.country(at: $0, side: Self.side) }
                            if row != model.hovered { model.hovered = row }
                        })
                    caption(tl.date)
                }
            }

            HStack(spacing: 10) {
                Button(action: onRandom) { Label("Random country", systemImage: "dice") }
                    .buttonStyle(PillStyle(prominent: model.selected == nil))
                Button(action: onDraw) {
                    Label(model.selected.map { "Draw from \(model.name($0))" } ?? "Draw a song", systemImage: "music.note")
                        .lineLimit(1)
                }
                .buttonStyle(PillStyle(prominent: model.selected != nil))
                .disabled(model.selected.map { !model.hasChart[$0] } ?? true)
            }
            .disabled(model.busy)
        }
        .padding(16)
        .frame(width: Self.width)
        .background {
            if model.flat { Color(white: 0.12) } else { GlobeBlur().overlay(Color.black.opacity(0.35)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
        .shadow(color: .black.opacity(model.flat ? 0 : 0.35), radius: 8, y: 3)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func caption(_ t: Date) -> some View {
        let (title, sub) = captionText(t)
        VStack(spacing: 3) {
            Text(title).font(.system(size: 18, weight: .semibold)).lineLimit(1)
            Text(sub).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(height: 42)
    }

    private func captionText(_ t: Date) -> (String, String) {
        if model.isSpinning {
            return (model.centre(at: t).map(model.name) ?? "…", "Spinning the globe…")
        }
        if let h = model.hovered, h != model.selected {
            return (model.name(h), model.hasChart[h] ? "Click to draw a song from its top 100" : "No Apple Music chart here")
        }
        if let s = model.selected {
            return (model.name(s), model.note ?? "Its top 100 on Apple Music")
        }
        return ("Pick a country", model.note ?? "Drag to turn the globe, click a country, or roll the dice")
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { v in
                if case .dragging = model.motion {} else { model.dragStart = model.view(at: Date()) }
                let r = Double(Self.side) / 2 * GlobeCanvas.fill
                let k = 180 / Double.pi / r
                model.motion = .dragging(Globe.View(lat: model.dragStart.lat + Double(v.translation.height) * k,
                                                    lon: model.dragStart.lon - Double(v.translation.width) * k))
            }
            .onEnded { v in
                let r = Double(Self.side) / 2 * GlobeCanvas.fill
                let k = 180 / Double.pi / r
                model.coast(lat: Double(v.velocity.height) * k, lon: -Double(v.velocity.width) * k)
            }
    }

    private var tap: some Gesture {
        SpatialTapGesture().onEnded { v in
            if let row = model.country(at: v.location, side: Self.side) { onChoose(row) }
        }
    }
}

private struct PillStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(Capsule().fill(prominent ? Color.white.opacity(configuration.isPressed ? 0.7 : 0.92)
                                                 : Color.white.opacity(configuration.isPressed ? 0.2 : 0.12)))
            .opacity(enabled ? 1 : 0.4)
    }
}

private struct GlobeBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The globe and, once a song is drawn, its card underneath.
struct GlobePanelView: View {
    @ObservedObject var model: GlobeModel
    let panel: GlobePanel

    var body: some View {
        VStack(spacing: 12) {
            GlobeSectionView(model: model, onRandom: { panel.random() }, onDraw: { panel.drawSelected() },
                             onChoose: { panel.choose($0) }, onClose: { panel.hide() })
            if model.showCard {
                SongCardView(model: model.card)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .padding(GlobePanel.margin)
        .animation(.easeOut(duration: 0.25), value: model.showCard)
    }
}

/// The country picker: the globe in its own floating panel at the top right, until closed. A
/// click on a country (or Random country) closes it and spins the globe on the wallpaper; when the
/// wallpaper can't be seen, the globe spins here instead.
@MainActor
final class GlobePanel: DrawPresenter {
    let model = GlobeModel()
    private var panel: FloatingPanel?
    static let margin: CGFloat = 14

    init() {
        model.card.onClose = { [weak self] in self?.model.showCard = false }
        model.card.onAgain = { [weak self] in self?.drawSelected() }
        model.card.onOpen = { [weak model] in
            if let t = model?.card.target { SongDraw.shared.reveal(t) }
        }
    }

    var isVisible: Bool { panel?.isVisible == true && (panel?.alphaValue ?? 0) > 0 }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        let size = CGSize(width: GlobeSectionView.width + 2 * Self.margin, height: 520 + SongCardView.size.height + 12 + 2 * Self.margin)
        let p = panel ?? FloatingPanel.make(size: size, content: GlobePanelView(model: model, panel: self))
        panel = p
        if !p.isVisible {
            p.placeTopRight()
            if model.selected == nil, case .still(let v) = model.motion { model.motion = .idle(from: v, at: Date()) }
        }
        p.fadeIn()
    }

    func hide() { panel?.fadeOut() }

    /// Spins the globe (on the wallpaper, or here) and stops on a country with a chart, then draws
    /// from it.
    func random() {
        guard !model.busy, !SongDraw.shared.isDrawing else { return }
        let rows = model.map.countries.indices.filter { model.map.countries[$0].chart && $0 != model.selected }
        guard let row = rows.randomElement() else { return }
        if SongDraw.shared.wallpaperCanShow { SongDraw.shared.spinGlobe(to: row); return }
        spin(to: row)
    }

    /// Spins the globe here, twice round, to `row`, then draws from it.
    func spin(to row: Int) {
        guard !model.busy else { return }
        model.busy = true
        model.note = nil
        model.selected = nil
        model.spin(to: row, turns: 2, duration: 3.2) { [weak self] in
            guard let self else { return }
            self.model.selected = row
            self.drawSelected()
        }
    }

    /// A click on a country: turn to it and draw, or say there's no chart there.
    func choose(_ row: Int) {
        guard !model.busy, !SongDraw.shared.isDrawing else { return }
        let c = model.map.countries[row]
        model.selected = row
        guard c.chart else {
            model.note = "No Apple Music chart in \(model.name(row))"
            model.motion = .still(model.view(at: Date()))
            return
        }
        model.note = nil
        if SongDraw.shared.wallpaperCanShow { SongDraw.shared.spinGlobe(to: row); return }
        model.busy = true
        model.spin(to: row, turns: 0, duration: 0.9) { [weak self] in self?.drawSelected() }
    }

    func drawSelected() {
        guard let row = model.selected, model.hasChart[row], !SongDraw.shared.isDrawing else {
            model.busy = false
            return
        }
        model.busy = true
        SongDraw.shared.draw(.country(model.map.countries[row].code), on: self)
    }

    // MARK: DrawPresenter

    func begin(spinning lines: [(String, String)]) {
        model.card.begin(spinning: lines)
        model.showCard = true
    }

    func say(_ note: String) { model.card.note = note }

    func land(on pick: Pick, reason: String, teasers: [(String, String)], outcome: SongDraw.Outcome) {
        model.card.land(on: pick, reason: reason, teasers: teasers, outcome: outcome) { [weak self] in self?.model.busy = false }
    }

    func nothing(_ note: String) {
        model.card.nothing(note)
        model.busy = false
    }

    func show(cover: CGImage, for key: String) { model.card.show(cover: cover, for: key) }
}
