import XCTest
@testable import LyricsCore

/// Every lyric line in these fixtures is invented for the tests.
final class LRCParserTests: XCTestCase {
    func testTimestampForms() {
        XCTAssertEqual(LRCParser.timestamp("1:05"), 65)
        XCTAssertEqual(LRCParser.timestamp("01:05.5") ?? -1, 65.5, accuracy: 1e-9)
        XCTAssertEqual(LRCParser.timestamp("01:05.25") ?? -1, 65.25, accuracy: 1e-9)
        XCTAssertEqual(LRCParser.timestamp("01:05.125") ?? -1, 65.125, accuracy: 1e-9)
        XCTAssertEqual(LRCParser.timestamp("01:05:25") ?? -1, 65.25, accuracy: 1e-9)
        XCTAssertEqual(LRCParser.timestamp("100:00.00"), 6000)
        XCTAssertNil(LRCParser.timestamp("ar:Someone"))
        XCTAssertNil(LRCParser.timestamp("01:75.00"))
        XCTAssertNil(LRCParser.timestamp("01:05.1234"))
        XCTAssertNil(LRCParser.timestamp("x1:05"))
    }

    func testBasicLinesSortedAndTrimmed() {
        let lrc = """
        [ti:Paper Lanterns]
        [ar:The Invented Band]
        [00:12.00] Lanterns drift over the quiet harbour
        [00:05.50]Morning hums in a borrowed key
        [00:20.750]Nobody here has learned the chorus
        """
        let l = LRCParser.parse(lrc)
        XCTAssertTrue(l.isSynced)
        XCTAssertEqual(l.metadata["ti"], "Paper Lanterns")
        XCTAssertEqual(l.metadata["ar"], "The Invented Band")
        XCTAssertEqual(l.lines.map(\.time), [5.5, 12, 20.75])
        XCTAssertEqual(l.lines.map(\.text), ["Morning hums in a borrowed key",
                                             "Lanterns drift over the quiet harbour",
                                             "Nobody here has learned the chorus"])
    }

    func testBOMAndCRLF() {
        let lrc = "\u{FEFF}[00:01.00]First made-up line\r\n[00:02.00]Second made-up line\r\n\r\n[00:03.00]Third\r"
        let l = LRCParser.parse(lrc)
        XCTAssertEqual(l.lines.count, 3)
        XCTAssertEqual(l.lines[0].text, "First made-up line")
        XCTAssertEqual(l.lines[0].time, 1)
        XCTAssertFalse(l.lines.contains { $0.text.contains("\r") })
    }

    func testRepeatedTimestampsAndTimedEmptyLines() {
        let lrc = """
        [00:10.00][00:40.00]Hum along, the kettle sings
        [00:15.00]
        [00:20.00]A verse about the weather
        """
        let l = LRCParser.parse(lrc)
        XCTAssertEqual(l.lines.map(\.time), [10, 15, 20, 40])
        XCTAssertEqual(l.lines[0].text, "Hum along, the kettle sings")
        XCTAssertEqual(l.lines[3].text, "Hum along, the kettle sings")
        XCTAssertEqual(l.lines[1].text, "", "a timed empty line is kept as a break")
    }

    func testOffsetTagShiftsEarlier() {
        let l = LRCParser.parse("[offset:+500]\n[00:10.00]Clockwork pigeons\n[00:00.20]Intro hum")
        XCTAssertEqual(l.lines.map(\.time), [0, 9.5])
        let later = LRCParser.parse("[offset:-250]\n[00:10.00]Clockwork pigeons")
        XCTAssertEqual(later.lines[0].time ?? -1, 10.25, accuracy: 1e-9)
    }

    func testEnhancedWordTags() {
        let lrc = "[00:10.00]<00:10.00>Velvet <00:10.50>static <00:11.25>hums<00:12.00>"
        let l = LRCParser.parse(lrc)
        let line = l.lines[0]
        XCTAssertEqual(line.text, "Velvet static hums")
        XCTAssertEqual(line.words?.map(\.text), ["Velvet ", "static ", "hums"])
        XCTAssertEqual(line.words?.map(\.start), [10, 10.5, 11.25])
        XCTAssertEqual(line.end, 12)
    }

    func testEnhancedWordTagsWithOffset() {
        let l = LRCParser.parse("[offset:1000]\n[00:10.00]<00:10.00>Tin <00:10.50>moon<00:11.00>")
        XCTAssertEqual(l.lines[0].time, 9)
        XCTAssertEqual(l.lines[0].words?.map(\.start), [9, 9.5])
        XCTAssertEqual(l.lines[0].end, 10)
    }

    func testBracketInsideLyricText() {
        let l = LRCParser.parse("[00:01.00][echo] the hallway answers")
        XCTAssertEqual(l.lines[0].text, "[echo] the hallway answers")
    }

    func testPlainTextWithoutTimestamps() {
        let l = LRCParser.parse("[ar:Nobody]\nFirst invented line\n\nSecond invented line\n")
        XCTAssertFalse(l.isSynced)
        XCTAssertEqual(l.lines.map(\.text), ["First invented line", "Second invented line"])
        XCTAssertEqual(l.metadata["ar"], "Nobody")
    }

    func testPlainHelper() {
        let l = Lyrics.plain("One made-up line\r\n\r\n  Two made-up line  \n")
        XCTAssertEqual(l.lines.map(\.text), ["One made-up line", "Two made-up line"])
        XCTAssertFalse(l.isSynced)
    }
}
