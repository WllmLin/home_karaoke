import Foundation

/// Demo catalogue. Audio is synthesized as a WAV backing track
/// (pad chords + bass + arpeggio) so the app works instantly with no media
/// files and no network. Lyrics below are original demo lyrics.

private let barSeconds: Double = 4 // seconds per lyric line / chord

private func makeLrc(_ lines: [String]) -> String {
    lines.enumerated().map { i, text in
        let t = Double(i) * barSeconds + 0.5
        return "\(formatLrcTime(t))\(text)"
    }.joined(separator: "\n")
}

private struct DemoSpec {
    var key: String
    var title: String
    var artist: String
    var hue: Double
    var rootMidi: Int
    /// Chord roots as scale-degree offsets (semitones) cycling per bar.
    var progression: [Int]
    var minor: [Bool]
    var lines: [String]
}

private let specs: [DemoSpec] = [
    DemoSpec(
        key: "neon-skyline", title: "Neon Skyline (Demo)", artist: "The Living Room Band",
        hue: 322, rootMidi: 57, progression: [0, -4, 5, 3], minor: [true, false, false, false],
        lines: [
            "City lights are humming low tonight",
            "Painting all the rooftops pink and bright",
            "You and me on the fire escape",
            "Drawing little stars we cannot name",
            "Sing it louder, let the whole block hear",
            "Every worry slowly disappears",
            "Neon skyline, keep on shining through",
            "Every color reminds me of you",
            "If the morning tries to steal the show",
            "We will chase it where the dreamers go",
            "Neon skyline, one more song to play",
            "Hold this moment till the break of day",
        ]
    ),
    DemoSpec(
        key: "summer-drive", title: "Summer Drive (Demo)", artist: "Demo Tapes",
        hue: 32, rootMidi: 60, progression: [0, 7, 9, 5], minor: [false, false, true, false],
        lines: [
            "Windows down on the old highway",
            "Chasing down the gold of a summer day",
            "Radio up and the map torn in two",
            "Every road sign is pointing to you",
            "Sing along to a song we half-know",
            "Make up the words and just let it flow",
            "Summer drive, keep the wheels in line",
            "Your hand dancing in the wind with mine",
            "Gas station coffee and a dashboard light",
            "We could keep on driving through the night",
            "Summer drive, do not ever end",
            "Round the corner, here we go again",
        ]
    ),
    DemoSpec(
        key: "midnight-coffee", title: "Midnight Coffee (Demo)", artist: "Sofa Sessions",
        hue: 205, rootMidi: 55, progression: [0, 3, 10, 8], minor: [true, false, false, true],
        lines: [
            "Kitchen light at a quarter to two",
            "Steam is rising on a cup for you",
            "Quiet house and a song in my head",
            "All the words that I never said",
            "Hum it soft so the walls stay asleep",
            "Some melodies are only ours to keep",
            "Midnight coffee, warm and slow",
            "Tell me everything I want to know",
            "When the last sip fades to blue",
            "I will still be singing here with you",
            "Midnight coffee, one more pour",
            "Then tomorrow we will sing some more",
        ]
    ),
]

let demoSongs: [Song] = specs.map { spec in
    Song(
        id: "demo-\(spec.key)", title: spec.title, artist: spec.artist, source: .demo,
        duration: Double(spec.lines.count) * barSeconds + 2,
        lyricsText: makeLrc(spec.lines), hue: spec.hue, demoKey: spec.key, fileName: nil
    )
}

// MARK: - WAV synthesis

private func midiHz(_ m: Int) -> Double { 440 * pow(2.0, Double(m - 69) / 12.0) }

private func addTone(
    _ buf: inout [Float], sampleRate: Int, freq: Double,
    startSec: Double, durSec: Double, gain: Double, harmonics: Int = 1
) {
    let start = Int(startSec * Double(sampleRate))
    let count = Int(durSec * Double(sampleRate))
    let attack = Int(0.02 * Double(sampleRate))
    for i in 0..<count {
        let idx = start + i
        if idx >= buf.count { break }
        let t = Double(i) / Double(sampleRate)
        let envAttack = min(1.0, Double(i) / Double(max(attack, 1)))
        let envRelease = min(1.0, Double(count - i) / (0.25 * Double(sampleRate)))
        let env = envAttack * envRelease
        var sample = sin(2 * .pi * freq * t)
        if harmonics > 1 { sample += 0.35 * sin(2 * .pi * freq * 2 * t) }
        if harmonics > 2 { sample += 0.15 * sin(2 * .pi * freq * 3 * t) }
        buf[idx] += Float(sample * gain * env)
    }
}

private func encodeWav(samples: [Float], sampleRate: Int) -> Data {
    var data = Data()
    let dataSize = samples.count * 2
    func appendString(_ s: String) { data.append(Data(s.utf8)) }
    func appendU32(_ v: UInt32) {
        var x = v.littleEndian
        withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
    }
    func appendU16(_ v: UInt16) {
        var x = v.littleEndian
        withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
    }
    appendString("RIFF"); appendU32(UInt32(36 + dataSize))
    appendString("WAVEfmt "); appendU32(16)
    appendU16(1) // PCM
    appendU16(1) // mono
    appendU32(UInt32(sampleRate)); appendU32(UInt32(sampleRate * 2))
    appendU16(2); appendU16(16)
    appendString("data"); appendU32(UInt32(dataSize))
    for sample in samples {
        let clamped = max(-1.0, min(1.0, Double(sample)))
        var v = Int16((clamped * 32767).rounded()).littleEndian
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    return data
}

private func synthesize(_ spec: DemoSpec) -> Data {
    let sampleRate = 22050
    let bars = spec.lines.count
    let total = Double(bars) * barSeconds + 2
    var buf = [Float](repeating: 0, count: Int(total * Double(sampleRate)))
    let arpPattern = [0, 1, 2, 1, 0, 2, 1, 2]

    for bar in 0..<bars {
        let degree = bar % spec.progression.count
        let root = spec.rootMidi + spec.progression[degree]
        let third = root + (spec.minor[degree] ? 3 : 4)
        let chord = [root, third, root + 7, root + 12]
        let barStart = Double(bar) * barSeconds
        for note in chord.prefix(3) {
            addTone(&buf, sampleRate: sampleRate, freq: midiHz(note),
                    startSec: barStart, durSec: barSeconds, gain: 0.05, harmonics: 2)
        }
        addTone(&buf, sampleRate: sampleRate, freq: midiHz(root - 12),
                startSec: barStart, durSec: barSeconds, gain: 0.12, harmonics: 2)
        addTone(&buf, sampleRate: sampleRate, freq: midiHz(root - 12),
                startSec: barStart + barSeconds / 2, durSec: barSeconds / 2, gain: 0.07, harmonics: 2)
        for step in 0..<8 {
            let note = chord[arpPattern[step]] + 12
            addTone(&buf, sampleRate: sampleRate, freq: midiHz(note),
                    startSec: barStart + Double(step) * (barSeconds / 8),
                    durSec: barSeconds / 8, gain: 0.09, harmonics: 3)
        }
    }
    let fade = Int(1.2 * Double(sampleRate))
    for i in 0..<fade {
        buf[buf.count - 1 - i] *= Float(i) / Float(fade)
    }
    return encodeWav(samples: buf, sampleRate: sampleRate)
}

/// Resolve (and cache on disk) a playable file URL for a demo song.
func demoAudioURL(forKey demoKey: String) throws -> URL {
    guard let spec = specs.first(where: { $0.key == demoKey }) else {
        throw NSError(
            domain: "HomeKaraoke", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Unknown demo song: \(demoKey)"]
        )
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("HomeKaraokeDemo", isDirectory: true)
    let url = dir.appendingPathComponent("\(demoKey).wav")
    if !FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try synthesize(spec).write(to: url)
    }
    return url
}
