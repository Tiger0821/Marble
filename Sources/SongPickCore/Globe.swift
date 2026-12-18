import Foundation

/// The world as dots, for Draw a Song's globe (data in WorldMapData.swift, made by
/// tools/worldmap/make_worldmap.py from Natural Earth, public domain).
public struct WorldMap: Sendable {
    public struct Country: Sendable, Equatable {
        /// Two-letter country code, lower case (Apple's storefront code).
        public let code: String
        /// Where its name and pin go, in degrees.
        public let lat: Double
        public let lon: Double
        /// Apple Music has a chart there.
        public let chart: Bool
    }

    public struct Dot: Sendable {
        public let point: SIMD3<Double>
        /// Row in `countries`.
        public let country: Int
    }

    public static let shared = WorldMap()

    public let countries: [Country]
    /// The land, one dot per lattice point.
    public let dots: [Dot]
    /// Small places with no dots of their own (rows in `countries`): drawn as one marker.
    public let markers: [Int]

    init() {
        countries = Self.table
        var dots: [Dot] = []
        if let data = Data(base64Encoded: Self.dotsBase64, options: .ignoreUnknownCharacters) {
            dots.reserveCapacity(data.count / 3)
            let bytes = [UInt8](data)
            var i = 0
            while i + 2 < bytes.count {
                let index = Int(bytes[i]) | Int(bytes[i + 1]) << 8
                dots.append(Dot(point: Globe.lattice(index), country: Int(bytes[i + 2])))
                i += 3
            }
        }
        self.dots = dots
        let withDots = Set(dots.map(\.country))
        markers = countries.indices.filter { !withDots.contains($0) }
    }

    public func index(of code: String) -> Int? {
        countries.firstIndex { $0.code == code.lowercased() }
    }

    /// Codes of every country with an Apple Music chart.
    public var chartCodes: [String] { countries.filter(\.chart).map(\.code) }

    /// The country at a point on the sphere: a small place's marker within about a degree, else
    /// the nearest land dot within about a dot's spacing. nil over the sea.
    public func country(at p: SIMD3<Double>) -> Int? {
        let near = cos(1.1 * .pi / 180)
        var best = -1.0, found: Int?
        for m in markers {
            let c = countries[m]
            let d = Globe.dot(p, Globe.point(lat: c.lat, lon: c.lon))
            if d > near && d > best { best = d; found = m }
        }
        if let found { return found }
        let reach = cos(Globe.spacing * 1.3)
        for dot in dots {
            let d = Globe.dot(p, dot.point)
            if d > reach && d > best { best = d; found = dot.country }
        }
        return found
    }
}

/// Points on the sphere and the globe's view. Unit vectors: x towards longitude 90° E, y towards
/// the North Pole, z towards latitude 0, longitude 0.
public enum Globe {
    public static var count: Int { WorldMap.latticeCount }

    /// Angle between neighbouring lattice points, in radians.
    public static var spacing: Double { sqrt(4 * .pi / Double(count)) }

    /// Point `i` of the Fibonacci lattice: `count` points spread evenly over the sphere. Must
    /// match `lattice()` in tools/worldmap/make_worldmap.py.
    public static func lattice(_ i: Int) -> SIMD3<Double> {
        let n = Double(count)
        let y = 1 - (Double(i) + 0.5) * 2 / n
        let r = sqrt(max(0, 1 - y * y))
        let t = Double.pi * (3 - sqrt(5)) * Double(i)
        return SIMD3(cos(t) * r, y, sin(t) * r)
    }

    public static func point(lat: Double, lon: Double) -> SIMD3<Double> {
        let φ = lat * .pi / 180, λ = lon * .pi / 180
        return SIMD3(cos(φ) * sin(λ), sin(φ), cos(φ) * cos(λ))
    }

    public static func latLon(_ p: SIMD3<Double>) -> (lat: Double, lon: Double) {
        (asin(max(-1, min(1, p.y))) * 180 / .pi, atan2(p.x, p.z) * 180 / .pi)
    }

    static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }

    /// Which way the globe faces: the latitude and longitude at its centre, in degrees.
    public struct View: Equatable, Sendable {
        public var lat: Double
        public var lon: Double

        /// How far up or down it can tilt.
        public static let maxTilt = 60.0

        public init(lat: Double, lon: Double) {
            self.lat = min(Self.maxTilt, max(-Self.maxTilt, lat))
            self.lon = lon
        }

        /// A point on the sphere as seen: x right, y up, z towards the viewer (z > 0: this side).
        public func project(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let λ = -lon * .pi / 180, φ = lat * .pi / 180
            // Turn the centre longitude to the front, then tilt the centre latitude level.
            let x = p.x * cos(λ) + p.z * sin(λ)
            let z1 = -p.x * sin(λ) + p.z * cos(λ)
            let y = p.y * cos(φ) - z1 * sin(φ)
            let z = p.y * sin(φ) + z1 * cos(φ)
            return SIMD3(x, y, z)
        }

        /// The sphere's point under (x, y) in the unit disc (y up), or nil off the globe.
        public func unproject(x: Double, y: Double) -> SIMD3<Double>? {
            let rr = x * x + y * y
            guard rr <= 1 else { return nil }
            let z = sqrt(1 - rr)
            let φ = lat * .pi / 180, λ = -lon * .pi / 180
            let py = y * cos(φ) + z * sin(φ)
            let z1 = -y * sin(φ) + z * cos(φ)
            let px = x * cos(λ) - z1 * sin(λ)
            let pz = x * sin(λ) + z1 * cos(λ)
            return SIMD3(px, py, pz)
        }

        /// The view facing a place.
        public static func facing(lat: Double, lon: Double) -> View { View(lat: lat, lon: lon) }
    }

    /// A spin from one view to another: `turns` whole extra turns eastward, then easing out onto
    /// the target. `at(u)` for u from 0 to 1.
    public struct Spin: Sendable {
        public let from: View
        public let to: View
        public let turns: Int

        public init(from: View, to: View, turns: Int) {
            self.from = from
            self.to = to
            self.turns = turns
        }

        /// Longitude to travel: the short way round, plus the extra turns (always eastward, so
        /// the globe turns the same way it spins when idle).
        public var lonDistance: Double {
            var d = (to.lon - from.lon).truncatingRemainder(dividingBy: 360)
            if d < 0 { d += 360 }
            return d + 360 * Double(turns)
        }

        /// Where it faces at `u` (0…1): slow at first, rapid by a third of the way, then a long
        /// slowing down onto the country.
        public func at(_ u: Double) -> View {
            let t = min(1, max(0, u))
            // Time pushed towards the start (so the speed peaks early), then eased in and out.
            let g = 1 - pow(1 - t, 1.5)
            let e = 0.5 - 0.5 * cos(Double.pi * g)
            return View(lat: from.lat + (to.lat - from.lat) * e, lon: from.lon + lonDistance * e)
        }
    }
}
