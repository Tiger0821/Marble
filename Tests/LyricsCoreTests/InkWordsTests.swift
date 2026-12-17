import XCTest
@testable import LyricsCore

/// Ink: words condense out of ink as they are sung, set like a poster. Invented lines only.
final class InkWordsTests: XCTestCase {
    /// A stand-in for real type: half an em per character.
    private let measure: (String) -> Double = { Double($0.count) * 0.5 }
    private let line = ["Paper", "boats", "drift", "past", "the", "quiet", "pier"]

    func testNothingUntilTheBlotGathersJustBeforeTheWord() {
        XCTAssertEqual(InkWords.ink(start: 10, end: 11, at: 9.5), .none)
        XCTAssertEqual(InkWords.ink(start: 10, end: 11, at: 10 - InkWords.gather), .none)
        let gathering = InkWords.ink(start: 10, end: 11, at: 9.95)
        XCTAssertGreaterThan(gathering.amount, 0)
        XCTAssertEqual(gathering.sharp, 0)
    }

    func testTheLettersSharpenOutOfTheBlot() {
        let early = InkWords.ink(start: 10, end: 11, at: 10.15)
        let late = InkWords.ink(start: 10, end: 11, at: 10 + InkWords.condense)
        XCTAssertLessThan(early.sharp, 0.5)
        XCTAssertEqual(late.sharp, 1, accuracy: 1e-9)
        XCTAssertEqual(late.amount, 1, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(early.amount, late.amount)
    }

    func testTheSungWordIsInTheSongsColourThenFades() {
        XCTAssertEqual(InkWords.ink(start: 10, end: 11, at: 10.5).accent, 1)
        XCTAssertEqual(InkWords.ink(start: 10, end: 11, at: 11).accent, 1)
        let fading = InkWords.ink(start: 10, end: 11, at: 11 + InkWords.accentFade / 2).accent
        XCTAssertGreaterThan(fading, 0.1)
        XCTAssertLessThan(fading, 0.9)
        XCTAssertEqual(InkWords.ink(start: 10, end: 11, at: 11 + InkWords.accentFade).accent, 0, accuracy: 1e-9)
    }

    func testALineMeltsAwayOnceTheNextStarts() {
        XCTAssertEqual(InkWords.melt(next: 20, at: 19.9), 0)
        XCTAssertEqual(InkWords.melt(next: nil, at: 30), 0)
        XCTAssertGreaterThan(InkWords.melt(next: 20, at: 20.4), 0.2)
        XCTAssertEqual(InkWords.melt(next: 20, at: 20 + InkWords.melt), 1, accuracy: 1e-9)
    }

    func testEveryLayoutKeepsItsWordsInsideTheBlockWithoutOverlaps() {
        var seen = Set<InkWords.Layout>()
        for index in 0..<60 {
            for aspect in [0.8, 2.0, 1.8] {
                let c = InkWords.compose(line: index, words: line, cjk: false, aspect: aspect, measure: measure)
                seen.insert(c.layout)
                XCTAssertEqual(c.boxes.count, line.count)
                XCTAssertGreaterThan(c.height, 0)
                for b in c.boxes {
                    XCTAssertGreaterThanOrEqual(b.x, -1e-9, "\(c.layout)")
                    XCTAssertLessThanOrEqual(b.x + b.width, 1 + 1e-9, "\(c.layout)")
                    XCTAssertGreaterThanOrEqual(b.y, -1e-9)
                    XCTAssertLessThanOrEqual(b.y + b.size, c.height + 1e-9, "\(c.layout)")
                    XCTAssertGreaterThan(b.size, 0)
                }
                for (i, a) in c.boxes.enumerated() {
                    for b in c.boxes[(i + 1)...] {
                        let apart = a.x + a.width <= b.x + 1e-9 || b.x + b.width <= a.x + 1e-9
                            || a.y + a.size * 0.95 <= b.y + 1e-9 || b.y + b.size * 0.95 <= a.y + 1e-9
                        XCTAssertTrue(apart, "\(c.layout) line \(index): \(a) overlaps \(b)")
                    }
                }
            }
        }
        XCTAssertEqual(seen, Set(InkWords.Layout.allCases))
    }

    func testRowsStretchToTheFullWidth() {
        let index = (0..<200).first { InkWords.compose(line: $0, words: line, cjk: false, aspect: 2, measure: measure).layout == .rows }!
        let c = InkWords.compose(line: index, words: line, cjk: false, aspect: 2, measure: measure)
        let rows = Dictionary(grouping: c.boxes, by: { $0.y })
        XCTAssertGreaterThan(rows.count, 1)
        for (_, row) in rows {
            let left = row.map(\.x).min()!, right = row.map { $0.x + $0.width }.max()!
            XCTAssertEqual(left, 0, accuracy: 1e-9)
            XCTAssertEqual(right, 1, accuracy: 1e-9)
        }
    }

    func testTheBlockTakesTheSpacesShape() {
        let index = (0..<200).first { InkWords.compose(line: $0, words: line, cjk: false, aspect: 2, measure: measure).layout == .rows }!
        let wide = InkWords.compose(line: index, words: line, cjk: false, aspect: 4, measure: measure)
        let tall = InkWords.compose(line: index, words: line, cjk: false, aspect: 0.7, measure: measure)
        XCTAssertGreaterThan(tall.height, wide.height)
    }

    func testALineAlwaysGetsTheSameLayout() {
        let a = InkWords.compose(line: 7, words: line, cjk: false, aspect: 1.8, measure: measure)
        let b = InkWords.compose(line: 7, words: line, cjk: false, aspect: 1.8, measure: measure)
        XCTAssertEqual(a, b)
    }

    func testOneWordFillsTheWidth() {
        let c = InkWords.compose(line: 3, words: ["Lanterns"], cjk: false, aspect: 2, measure: measure)
        XCTAssertEqual(c.layout, .rows)
        XCTAssertEqual(c.boxes[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(c.boxes[0].width, 1, accuracy: 1e-9)
    }

    func testTheKeyWordIsTheBiggest() {
        let index = (0..<200).first { InkWords.compose(line: $0, words: line, cjk: false, aspect: 2, measure: measure).layout == .keyWord }!
        let c = InkWords.compose(line: index, words: line, cjk: false, aspect: 2, measure: measure)
        let biggest = c.boxes.indices.max { c.boxes[$0].size < c.boxes[$1].size }!
        XCTAssertEqual(line[biggest].count, line.map(\.count).max())
        XCTAssertGreaterThan(c.boxes[biggest].size, 2.5 * c.boxes.map(\.size).min()!)
    }

    func testChineseIsOnlySetInRowsOrStairs() {
        let chars = Array("纸船漂过安静的码头").map(String.init)
        var seen = Set<InkWords.Layout>()
        for index in 0..<80 {
            seen.insert(InkWords.compose(line: index, words: chars, cjk: true, aspect: 1.8) { _ in 1 }.layout)
        }
        XCTAssertEqual(seen, [.rows, .stairs])
    }

    func testSplitKeepsOrderAndFillsEveryRow() {
        let widths = [1.0, 0.5, 2.0, 0.5, 0.5, 1.5]
        for r in 1...6 {
            let rows = InkWords.split(widths, gap: 0.2, into: r)
            XCTAssertEqual(rows.count, r)
            XCTAssertEqual(rows.flatMap { Array($0) }, Array(0..<6))
            XCTAssertFalse(rows.contains { $0.isEmpty })
        }
    }
}
