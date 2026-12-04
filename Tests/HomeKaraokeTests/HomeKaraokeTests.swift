import AVFoundation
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

@Suite struct MicMixerTests {
    @Test func gainAndWetValuesClampToRange() {
        #expect(MicAudioMath.clampGain(-1) == 0)
        #expect(MicAudioMath.clampGain(0.5) == 0.5)
        #expect(MicAudioMath.clampGain(99) == 2)
        #expect(MicAudioMath.clampGain(.nan) == 1)
        #expect(MicAudioMath.clampGain(.infinity) == 1)
        #expect(MicAudioMath.clampUnit(-0.2) == 0)
        #expect(MicAudioMath.clampUnit(1.5) == 1)
        #expect(MicAudioMath.clampEchoDelay(0) == 0.05)
        #expect(MicAudioMath.clampEchoDelay(9) == 0.6)
    }

    @Test func settingsClampAndMuteSilencesEffectiveGain() {
        let loud = MicMixSettings(gain: 10, echoWet: 2, reverbWet: -1, echoDelayTime: 9)
        #expect(loud.clamped == MicMixSettings(
            gain: 2, echoWet: 1, reverbWet: 0, echoDelayTime: 0.6
        ))
        #expect(loud.effectiveGain == 2)
        var muted = loud
        muted.isMuted = true
        #expect(muted.effectiveGain == 0)
    }

    @Test func gainConvertsToDecibels() {
        #expect(abs(MicAudioMath.decibels(forGain: 1)) < 0.001)
        #expect(abs(MicAudioMath.decibels(forGain: 2) - 6.02) < 0.01)
        #expect(abs(MicAudioMath.decibels(forGain: 0.5) + 6.02) < 0.01)
        #expect(MicAudioMath.decibels(forGain: 0) == -24)
        // Out-of-range gain is clamped before conversion.
        #expect(MicAudioMath.decibels(forGain: 100) == MicAudioMath.decibels(forGain: 2))
    }

    @Test func rmsPeakAndMeterLevels() {
        #expect(MicAudioMath.rms(of: []) == 0)
        #expect(MicAudioMath.rms(of: [0, 0, 0]) == 0)
        #expect(abs(MicAudioMath.rms(of: [0.5, -0.5, 0.5, -0.5]) - 0.5) < 0.0001)
        #expect(MicAudioMath.peak(of: [0.1, -0.9, 0.3]) == 0.9)
        #expect(MicAudioMath.meterLevel(forRMS: 0) == 0)
        #expect(MicAudioMath.meterLevel(forRMS: 1) == 1)
        let quiet = MicAudioMath.meterLevel(forRMS: 0.01)
        let medium = MicAudioMath.meterLevel(forRMS: 0.1)
        #expect(quiet > 0 && quiet < medium && medium < 1)
    }

    @Test func permissionStatesMapFromAuthorizationStatus() {
        #expect(MicPermissionState.from(.authorized) == .authorized)
        #expect(MicPermissionState.from(.denied) == .denied)
        #expect(MicPermissionState.from(.restricted) == .restricted)
        #expect(MicPermissionState.from(.notDetermined) == .notDetermined)
    }

    @Test func inputEnumerationDoesNotCrashAndIDsAreUnique() {
        let devices = MicDeviceEnumerator.inputDevices()
        #expect(Set(devices.map(\.id)).count == devices.count)
        #expect(devices.allSatisfy { !$0.name.isEmpty })
    }

    @Test @MainActor func micSettingsPersistAcrossEngineInstances() throws {
        let suite = "HomeKaraokeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = MicMixerEngine(defaults: defaults, autoRestore: false)
        first.gain = 1.4
        first.echoWet = 0.35
        first.reverbWet = 0.5
        first.echoDelayTime = 0.3
        first.isMuted = true

        let second = MicMixerEngine(defaults: defaults, autoRestore: false)
        #expect(abs(second.gain - 1.4) < 0.0001)
        #expect(abs(second.echoWet - 0.35) < 0.0001)
        #expect(abs(second.reverbWet - 0.5) < 0.0001)
        #expect(abs(second.echoDelayTime - 0.3) < 0.0001)
        #expect(second.isMuted)
        #expect(!second.isRunning)
    }

    @Test @MainActor func unknownSavedInputFallsBackToSystemDefault() throws {
        let suite = "HomeKaraokeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("no-such-device-uid", forKey: "mic.selectedInputID")

        let mic = MicMixerEngine(defaults: defaults, autoRestore: false)
        #expect(mic.selectedInputID == nil)
    }
}
