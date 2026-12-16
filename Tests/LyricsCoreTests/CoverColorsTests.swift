import XCTest
@testable import LyricsCore

/// Covers here are made of flat colour bands; no real artwork is used.
final class CoverColorsTests: XCTestCase {
    /// A 100 × 100 cover of horizontal bands: (colour, share of the rows).
    private func cover(_ bands: [(RGB, Double)], size: Int = 100) -> [UInt8] {
        var rows: [RGB] = []
        for (c, share) in bands { rows += Array(repeating: c, count: Int((share * Double(size)).rounded())) }
        while rows.count < size { rows.append(bands.last!.0) }
        var px: [UInt8] = []
        for y in 0..<size {
            let c = rows[y]
            for _ in 0..<size { px += [UInt8(c.r * 255), UInt8(c.g * 255), UInt8(c.b * 255), 255] }
        }
        return px
    }

    private func hueDegrees(_ c: RGB) -> Double { c.hsv.h * 360 }

    private func assertHue(_ c: RGB, near degrees: Double, file: StaticString = #filePath, line: UInt = #line) {
        let d = abs(hueDegrees(c) - degrees)
        XCTAssertLessThan(min(d, 360 - d), 12, "hue \(hueDegrees(c))° (\(c.hex)), wanted ~\(degrees)°", file: file, line: line)
    }

    func testLargestHueComesFirst() {
        let px = cover([(RGB(0.9, 0.1, 0.1), 0.7), (RGB(0.1, 0.2, 0.9), 0.3)])
        let colors = CoverColors.pick(rgba: px, width: 100, height: 100)
        XCTAssertEqual(colors.count, 2)
        assertHue(colors[0], near: 0)
        assertHue(colors[1], near: 232)
    }

    func testBlackAndWhiteCoverHasNoColours() {
        let greys = (0..<10).map { (RGB(Double($0) / 9, Double($0) / 9, Double($0) / 9), 0.1) }
        XCTAssertEqual(CoverColors.pick(rgba: cover(greys), width: 100, height: 100), [])
    }

    func testTinySpeckIsIgnoredButASmallPatchCounts() {
        let grey = RGB(0.5, 0.5, 0.5), green = RGB(0.1, 0.8, 0.2)
        XCTAssertEqual(CoverColors.pick(rgba: cover([(green, 0.005), (grey, 0.995)], size: 400), width: 400, height: 400), [])
        let patch = CoverColors.pick(rgba: cover([(green, 0.05), (grey, 0.95)]), width: 100, height: 100)
        XCTAssertEqual(patch.count, 1)
        assertHue(patch[0], near: 128)
    }

    func testNearbyHuesAreOneColour() {
        let px = cover([(RGB(0.95, 0.5, 0.1), 0.5), (RGB(0.95, 0.6, 0.15), 0.5)])   // two oranges
        XCTAssertEqual(CoverColors.pick(rgba: px, width: 100, height: 100).count, 1)
    }

    func testAtMostCountAndMinorTintsDropped() {
        let px = cover([(RGB(0.9, 0.1, 0.1), 0.4), (RGB(0.1, 0.8, 0.2), 0.3), (RGB(0.1, 0.2, 0.9), 0.25),
                        (RGB(0.9, 0.9, 0.1), 0.05)])
        let three = CoverColors.pick(rgba: px, width: 100, height: 100, count: 3)
        XCTAssertEqual(three.count, 3)
        XCTAssertEqual(CoverColors.pick(rgba: px, width: 100, height: 100, count: 2).count, 2)
        // A 3% tint beside a big red is too minor to be a colour.
        let tinted = cover([(RGB(0.9, 0.1, 0.1), 0.97), (RGB(0.1, 0.2, 0.9), 0.03)])
        XCTAssertEqual(CoverColors.pick(rgba: tinted, width: 100, height: 100).count, 1)
    }

    func testDarkColoursAreBrightenedToGlow() {
        let colors = CoverColors.pick(rgba: cover([(RGB(0.35, 0.05, 0.08), 1)]), width: 100, height: 100)
        XCTAssertEqual(colors.count, 1)
        assertHue(colors[0], near: 354)
        XCTAssertGreaterThanOrEqual(colors[0].hsv.v, 0.8)
        XCTAssertGreaterThanOrEqual(colors[0].hsv.s, 0.55)
    }

    func testTransparentPixelsAreSkipped() {
        var px = cover([(RGB(0.1, 0.2, 0.9), 1)])
        for i in stride(from: 3, to: px.count, by: 4) { px[i] = 0 }
        XCTAssertEqual(CoverColors.pick(rgba: px, width: 100, height: 100), [])
    }

    func testHexAndHSVRoundTrip() {
        XCTAssertEqual(RGB(hex: "#FF8000")?.hex, "#FF8000")
        XCTAssertNil(RGB(hex: "12345"))
        for c in [RGB(1, 0.5, 0), RGB(0.2, 0.4, 0.9), RGB(0.7, 0.1, 0.6)] {
            let (h, s, v) = c.hsv
            let back = RGB(h: h, s: s, v: v)
            XCTAssertEqual(back.r, c.r, accuracy: 1e-9)
            XCTAssertEqual(back.g, c.g, accuracy: 1e-9)
            XCTAssertEqual(back.b, c.b, accuracy: 1e-9)
        }
    }
}

final class CoverSearchTests: XCTestCase {
    /// Invented artists and albums.
    private let response = """
    {"resultCount":3,"results":[
      {"artistName":"Someone Else","collectionName":"Made-Up Album","artworkUrl100":"https://example.com/a/100x100bb.jpg"},
      {"artistName":"The Invented Band & Friends","collectionName":"Made-Up Album","artworkUrl100":"https://example.com/b/100x100bb.jpg"},
      {"artistName":"The Invented Band","collectionName":"Made-Up Album","artworkUrl100":"https://example.com/c/100x100bb.jpg"}
    ]}
    """

    func testPicksTheFirstResultByTheArtistAtTheAskedSize() {
        let url = CoverSearch.artworkURL(in: Data(response.utf8), artist: "the invented band")
        XCTAssertEqual(url?.absoluteString, "https://example.com/b/300x300bb.jpg")
    }

    func testNoResultByTheArtistIsNoCover() {
        XCTAssertNil(CoverSearch.artworkURL(in: Data(response.utf8), artist: "Nobody We Know"))
        XCTAssertNil(CoverSearch.artworkURL(in: Data("not json".utf8), artist: "The Invented Band"))
    }

    func testQuerySendsOnlyArtistAndAlbumOrTitle() {
        func items(_ u: URL) -> [String: String] {
            Dictionary(uniqueKeysWithValues: URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        }
        let byAlbum = items(CoverSearch.url(artist: "The Invented Band", album: "Made-Up Album", title: "Paper Lanterns"))
        XCTAssertEqual(byAlbum["term"], "The Invented Band Made-Up Album")
        XCTAssertEqual(byAlbum["entity"], "album")
        let byTitle = items(CoverSearch.url(artist: "A+B", album: "", title: "Paper Lanterns"))
        XCTAssertEqual(byTitle["term"], "A+B Paper Lanterns")   // "+" is escaped, not read as a space
        XCTAssertEqual(byTitle["entity"], "song")
        XCTAssertEqual(Set(byAlbum.keys), ["term", "media", "entity", "limit"])
    }

    func testSearchUsesTheNetworkClient() async throws {
        let http = StubHTTP()
        http.routes["/search"] = (200, response)
        let url = try await CoverSearch(http: http).artworkURL(artist: "The Invented Band", album: "Made-Up Album", title: "")
        XCTAssertEqual(url?.absoluteString, "https://example.com/b/300x300bb.jpg")
        XCTAssertEqual(http.paths, ["/search"])
    }

    // MARK: Accent

    func testTheAccentIsTheMostVividColourAndReads() {
        let grey = RGB(0.5, 0.5, 0.5), navy = RGB(0.08, 0.1, 0.45), orange = RGB(1.0, 0.48, 0.22)
        XCTAssertEqual(CoverColors.accent([grey, navy, orange], darkBackground: true), orange)
        let lifted = CoverColors.accent([grey, navy], darkBackground: true)!
        XCTAssertGreaterThanOrEqual(lifted.luma, 0.5)
        XCTAssertGreaterThan(lifted.b, lifted.r)    // still blue
        let deep = CoverColors.accent([orange], darkBackground: false)!
        XCTAssertLessThanOrEqual(deep.luma, 0.35)
        XCTAssertGreaterThan(deep.r, deep.b)
        XCTAssertNil(CoverColors.accent([grey, RGB(0.9, 0.88, 0.9)], darkBackground: true))
        XCTAssertNil(CoverColors.accent([], darkBackground: true))
    }
}
