import Foundation
import Testing
@testable import HomeKaraoke

@Suite struct LRCParserTests {
    @Test func parseTimedLinesAndMetadata() {
        let parsed = parseLrc("[ti:My Song]\n[00:01.50]Hello\n[00:03.00]World")
        #expect(parsed.timed)
        #expect(parsed.meta["ti"] == "My Song")
        #expect(parsed.lines == [
            LyricLine(time: 1.5, text: "Hello"),
            LyricLine(time: 3, text: "World"),
        ])
    }

    @Test func multipleTimeTagsExpandAndSort() {
        let parsed = parseLrc("[00:10.00][00:02.00]Chorus")
        #expect(parsed.lines.map(\.time) == [2, 10])
        #expect(parsed.lines.allSatisfy { $0.text == "Chorus" })
    }

    @Test func offsetTagAppliedInMilliseconds() {
        let parsed = parseLrc("[offset:500]\n[00:01.00]Line")
        #expect(abs(parsed.lines[0].time - 1.5) < 0.0001)
    }

    @Test func formatLrcTimeRoundTrip() {
        let parsed = parseLrc("\(formatLrcTime(65.25))Round trip")
        #expect(abs(parsed.lines[0].time - 65.25) < 0.0001)
        #expect(parsed.lines[0].text == "Round trip")
    }

    @Test func plainTextIsUntimed() {
        #expect(!parseLrc("just some words\nmore words").timed)
    }

    @Test func plainTextSpreadsAcrossDuration() {
        let lines = plainTextToLines("a\nb\nc", duration: 32, leadIn: 2)
        #expect(lines.count == 3)
        #expect(lines[0].time == 2)
        #expect(lines[1].time > lines[0].time)
        #expect(lines[2].time < 32)
    }

    @Test func timedLrcPreferredOverSpreading() {
        let lines = toLyricLines("[00:05.00]Timed", duration: 100)
        #expect(lines == [LyricLine(time: 5, text: "Timed")])
    }

    @Test func emptyInputGivesNoLines() {
        #expect(toLyricLines(nil, duration: 100).isEmpty)
        #expect(toLyricLines("   ", duration: 100).isEmpty)
    }

    @Test func findActiveIndexBoundaries() {
        let lines = [
            LyricLine(time: 0, text: "a"),
            LyricLine(time: 4, text: "b"),
            LyricLine(time: 8, text: "c"),
        ]
        #expect(findActiveIndex(lines, at: -1) == -1)
        #expect(findActiveIndex(lines, at: 0) == 0)
        #expect(findActiveIndex(lines, at: 3.9) == 0)
        #expect(findActiveIndex(lines, at: 4) == 1)
        #expect(findActiveIndex(lines, at: 99) == 2)
        #expect(findActiveIndex([], at: 5) == -1)
    }

    @Test func demoCatalogueHasPlayableSongs() throws {
        #expect(demoSongs.count == 3)
        for song in demoSongs {
            #expect(song.source == .demo)
            let lines = toLyricLines(song.lyricsText, duration: song.duration ?? 0)
            #expect(lines.count == 12)
            let url = try demoAudioURL(forKey: try #require(song.demoKey))
            let data = try Data(contentsOf: url)
            #expect(data.count > 44)
            #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        }
    }
}

@Suite struct QueueManagerTests {
    @Test func enqueuePlayNextFirstAndShiftInOrder() {
        var q = QueueManager()
        q.enqueue("a")
        q.enqueue("b")
        q.enqueueNext("urgent")
        #expect(q.items == ["urgent", "a", "b"])
        #expect(q.peek() == "urgent")
        #expect(q.shiftNext() == "urgent")
        #expect(q.shiftNext() == "a")
        #expect(q.length == 1)
    }

    @Test func reorderAndRemoveIgnoringOutOfRange() {
        var q = QueueManager()
        ["a", "b", "c"].forEach { q.enqueue($0) }
        q.move(from: 2, to: 0)
        #expect(q.items == ["c", "a", "b"])
        q.move(from: 0, to: 9)
        #expect(q.items == ["c", "a", "b"])
        q.removeAt(1)
        #expect(q.items == ["c", "b"])
        q.removeAt(-1)
        #expect(q.items == ["c", "b"])
        q.clear()
        #expect(q.items.isEmpty)
        #expect(q.shiftNext() == nil)
    }
}
