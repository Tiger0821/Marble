import XCTest
@testable import LyricsCore

final class ShoutChunksTests: XCTestCase {
    private func words(_ s: String) -> [TimedWord] {
        s.split(separator: " ").enumerated().map {
            TimedWord(text: String($0.element) + " ", start: Double($0.offset), end: Double($0.offset) + 1, weight: 1)
        }
    }
    private func plan(_ s: String, cjk: Bool = false) -> [[Int]] {
        ShoutChunks.plan(words(s), cjk: cjk).map { Array($0) }
    }

    func testEmpty() { XCTAssertEqual(plan(""), []) }
    func testOneWord() { XCTAssertEqual(plan("hello"), [[0]]) }
    func testPairsShortWords() { XCTAssertEqual(plan("i love you so much"), [[0, 1], [2, 3], [4]]) }
    func testPunctuationEndsAChunk() { XCTAssertEqual(plan("well, i know"), [[0], [1, 2]]) }
    func testLongWordStandsAlone() { XCTAssertEqual(plan("a wonderful day"), [[0], [1], [2]]) }
    func testEveryWordIsInExactlyOneChunk() {
        let w = words("one two, three wonderful four five! six")
        let flat = ShoutChunks.plan(w, cjk: false).flatMap { Array($0) }
        XCTAssertEqual(flat, Array(w.indices))
    }
    func testCJKTakesThree() {
        let w = "我 爱 你 中 国".split(separator: " ").enumerated().map {
            TimedWord(text: String($0.element), start: Double($0.offset), end: Double($0.offset) + 1, weight: 1)
        }
        XCTAssertEqual(ShoutChunks.plan(w, cjk: true).map { Array($0) }, [[0, 1, 2], [3, 4]])
    }
}
