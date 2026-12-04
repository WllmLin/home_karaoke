import AVFoundation
import Foundation

/// App state + persistence. Uploads are copied into
/// ~/Library/Application Support/HomeKaraoke/Songs/ with a library.json index,
/// so they survive relaunch. Demo songs are synthesized and never stored here.
@MainActor
final class LibraryStore: ObservableObject {
    @Published var songs: [Song] = []
    @Published var queue = QueueManager()
    @Published private(set) var currentID: String?
    @Published private(set) var lyricLines: [LyricLine] = []
    @Published var lyricOffset: Double = 0
    @Published var lyricSize: Double = 22
    @Published private(set) var statusMessage = "Ready"
    @Published private(set) var statusIsError = false
    @Published var toastMessage: String?
    @Published var isStageMode = false

    let player = PlayerEngine()
    /// Live mic monitor mixed alongside the backing track (see MicMixerEngine).
    let mic = MicMixerEngine()

    private var history: [String] = []
    private var toastTask: Task<Void, Never>?

    private var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("HomeKaraoke", isDirectory: true)
    }
    private var songsDir: URL { supportDir.appendingPathComponent("Songs", isDirectory: true) }
    private var libraryFile: URL { supportDir.appendingPathComponent("library.json") }

    var currentSong: Song? { songs.first { $0.id == currentID } }

    init() {
        songs = demoSongs + loadUploads()

        player.onEnded = { [weak self] in self?.playNext(fromEnded: true) }
        player.onDurationLoaded = { [weak self] seconds in
            guard let self, let id = self.currentID,
                  let idx = self.songs.firstIndex(where: { $0.id == id }) else { return }
            self.songs[idx].duration = seconds
            // Plain-text lyrics need the real duration to spread over.
            self.buildLyrics()
        }
        player.onError = { [weak self] message in
            if self?.currentID != nil {
                self?.setStatus("Playback error: \(message)", isError: true)
            }
        }
    }

    // MARK: - Status / toast

    func setStatus(_ message: String, isError: Bool = false) {
        statusMessage = message
        statusIsError = isError
    }

    func toast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.4))
            if !Task.isCancelled { self?.toastMessage = nil }
        }
    }

    // MARK: - Lyrics

    func buildLyrics() {
        guard let song = currentSong else {
            lyricLines = []
            return
        }
        let duration = player.duration > 0 ? player.duration : (song.duration ?? 0)
        lyricLines = toLyricLines(song.lyricsText, duration: duration)
    }

    // MARK: - Playback

    private func resolveAudioURL(_ song: Song) throws -> URL {
        switch song.source {
        case .demo:
            guard let demoKey = song.demoKey else {
                throw NSError(
                    domain: "HomeKaraoke", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Demo song is missing its audio key."]
                )
            }
            return try demoAudioURL(forKey: demoKey)
        case .upload:
            guard let fileName = song.fileName else {
                throw NSError(
                    domain: "HomeKaraoke", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Uploaded audio was not found."]
                )
            }
            return songsDir.appendingPathComponent(fileName)
        }
    }

    func playSong(_ id: String, pushHistory: Bool = true) {
        guard let song = songs.first(where: { $0.id == id }) else { return }
        if pushHistory, let currentID, currentID != id { history.append(currentID) }
        currentID = id
        setStatus("Loading…")
        buildLyrics()

        do {
            let url = try resolveAudioURL(song)
            if song.source == .upload, !FileManager.default.fileExists(atPath: url.path) {
                throw NSError(
                    domain: "HomeKaraoke", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Uploaded audio was not found."]
                )
            }
            player.load(url: url)
            player.play()
            setStatus("Now playing — grab the mic! 🎤")
        } catch {
            setStatus("Could not start audio: \(error.localizedDescription)", isError: true)
        }
    }

    func togglePlay() {
        if currentID == nil, let first = songs.first {
            playSong(first.id)
            return
        }
        player.toggle()
    }

    func playNext(fromEnded: Bool = false) {
        if let queued = queue.shiftNext() {
            playSong(queued)
            return
        }
        guard let currentID, let idx = songs.firstIndex(where: { $0.id == currentID }) else { return }
        if idx + 1 < songs.count {
            playSong(songs[idx + 1].id)
        } else if fromEnded {
            setStatus("That was the last song — queue another one! 🎉")
        }
    }

    func playPrev() {
        if player.currentTime > 3 {
            player.seek(to: 0)
            return
        }
        if let prev = history.popLast() {
            playSong(prev, pushHistory: false)
        }
    }

    // MARK: - Queue

    func enqueue(_ id: String) {
        queue.enqueue(id)
        toast("Added to Up Next 🎶")
    }
    func queueMoveUp(_ index: Int) { queue.move(from: index, to: index - 1) }
    func queueMoveDown(_ index: Int) { queue.move(from: index, to: index + 1) }
    func queueRemove(_ index: Int) { queue.removeAt(index) }
    func queueClear() { queue.clear() }

    // MARK: - Uploads

    private static let audioExtensions: Set<String> = ["mp3", "wav", "ogg", "m4a", "aac", "flac", "mp4", "webm"]
    private static let lyricExtensions: Set<String> = ["lrc", "txt"]

    private func baseName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.lowercased()
    }

    private func prettifyTitle(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
            .replacingOccurrences(of: "[_\\-]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? "Untitled Song" : base.capitalized
    }

    private func hueFromString(_ s: String) -> Double {
        var h = 0
        for unit in s.utf16 { h = (h * 31 + Int(unit)) % 360 }
        return Double(h)
    }

    private func readTextFile(_ url: URL) -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func probeDuration(_ url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        if let loaded = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loaded)
            return seconds.isFinite ? seconds : nil
        }
        return nil
    }

    func importFiles(_ urls: [URL]) async {
        let audioFiles = urls.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
        let lyricFiles = urls.filter {
            Self.lyricExtensions.contains($0.pathExtension.lowercased()) && !audioFiles.contains($0)
        }

        if audioFiles.isEmpty {
            // Lyrics-only drop attaches to the current song when there is exactly one file.
            if lyricFiles.count == 1, currentSong != nil, let text = readTextFile(lyricFiles[0]) {
                attachLyricsText(text)
            } else {
                toast("No audio files found. Drop an MP3/WAV/MP4 (plus an optional matching .lrc).")
            }
            return
        }

        var lyricByBase: [String: URL] = [:]
        for f in lyricFiles { lyricByBase[baseName(f)] = f }
        // Convenience: one song + one differently-named lyric file still pair up.
        let fallbackLyric = (audioFiles.count == 1 && lyricFiles.count == 1) ? lyricFiles[0] : nil

        do {
            try FileManager.default.createDirectory(at: songsDir, withIntermediateDirectories: true)
        } catch {
            toast("Could not create the song library folder.")
            return
        }

        var added = 0
        for file in audioFiles {
            let lyricFile = lyricByBase[baseName(file)] ?? fallbackLyric
            let lyricsText = lyricFile.flatMap(readTextFile)
            let id = UUID().uuidString
            let ext = file.pathExtension.isEmpty ? "mp3" : file.pathExtension
            let destName = "\(id).\(ext)"
            let dest = songsDir.appendingPathComponent(destName)

            let scoped = file.startAccessingSecurityScopedResource()
            var copied = false
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: file, to: dest)
                copied = true
            } catch {
                copied = false
            }
            if scoped { file.stopAccessingSecurityScopedResource() }

            guard copied else {
                toast("Could not save “\(file.lastPathComponent)” — disk may be full or unavailable.")
                continue
            }
            let duration = await probeDuration(dest)
            songs.append(Song(
                id: id, title: prettifyTitle(file.lastPathComponent), artist: "My Uploads",
                source: .upload, duration: duration, lyricsText: lyricsText,
                hue: hueFromString(file.lastPathComponent), demoKey: nil, fileName: destName
            ))
            added += 1
        }
        saveUploads()
        if added > 0 {
            toast("Added \(added) song\(added == 1 ? "" : "s") to your library. Press ▶ to sing!")
        }
    }

    func attachLyricsText(_ text: String) {
        guard let id = currentID, let idx = songs.firstIndex(where: { $0.id == id }) else {
            toast("Play a song first, then attach its lyrics.")
            return
        }
        songs[idx].lyricsText = text
        if songs[idx].source == .upload { saveUploads() }
        buildLyrics()
        toast("Lyrics attached — they will highlight as the song plays.")
    }

    func attachLyricsFile(_ url: URL) {
        if let text = readTextFile(url) { attachLyricsText(text) }
    }

    func deleteSong(_ id: String) {
        guard let song = songs.first(where: { $0.id == id }), song.source == .upload else { return }
        if let fileName = song.fileName {
            try? FileManager.default.removeItem(at: songsDir.appendingPathComponent(fileName))
        }
        songs.removeAll { $0.id == id }
        queue.removeAll(matching: id)
        if currentID == id {
            player.pause()
            currentID = nil
            lyricLines = []
        }
        saveUploads()
        toast("Removed “\(song.title)” from your library.")
    }

    // MARK: - Persistence

    private func loadUploads() -> [Song] {
        guard let data = try? Data(contentsOf: libraryFile),
              let decoded = try? JSONDecoder().decode([Song].self, from: data) else { return [] }
        return decoded.filter { $0.source == .upload }
    }

    private func saveUploads() {
        let uploads = songs.filter { $0.source == .upload }
        do {
            try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(uploads)
            try data.write(to: libraryFile, options: .atomic)
        } catch {
            setStatus("Could not save the song library.", isError: true)
        }
    }
}
