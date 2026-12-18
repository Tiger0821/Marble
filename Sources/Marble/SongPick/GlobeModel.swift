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
