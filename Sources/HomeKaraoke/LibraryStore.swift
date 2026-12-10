import AVFoundation
import Foundation

/// App state + persistence. Uploaded files are copied into
/// ~/Library/Application Support/HomeKaraoke/Songs/ with a library.json index,
/// so they survive relaunch. Library folders are scanned recursively and their
/// songs are linked in place (`Song.filePath`), so big collections cost no
/// extra disk. Demo songs are synthesized and never stored here.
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
    /// Folders whose songs are linked into the library (rescanned on launch).
    @Published private(set) var libraryFolders: [String] = []
    /// Progress text for long library jobs (folder scans, bulk lyric lookups).
    @Published private(set) var libraryActivity: String?

    let player = PlayerEngine()
    /// Live mic monitor mixed alongside the backing track (see MicMixerEngine).
    let mic = MicMixerEngine()

    private var history: [String] = []
    private var isLibraryJobRunning = false
    private static let foldersKey = "HomeKaraoke.libraryFolders"
    /// Linked songs the user deleted; rescans skip them.
    private static let ignoredPathsKey = "HomeKaraoke.ignoredPaths"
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
        libraryFolders = UserDefaults.standard.stringArray(forKey: Self.foldersKey) ?? []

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
        // Pick up songs added to library folders since the last launch.
        if !libraryFolders.isEmpty {
            Task { await rescanFolders(announce: false) }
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
            if let filePath = song.filePath { return URL(fileURLWithPath: filePath) }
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

    private func baseName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.lowercased()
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

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// Drop / picker entry point. Folders become linked library folders;
    /// files are copied into the app's library.
    func importFiles(_ urls: [URL]) async {
        let folders = urls.filter(isDirectory)
        let files = urls.filter { !isDirectory($0) }
        if !folders.isEmpty { await addLibraryFolders(folders) }
        if !files.isEmpty || folders.isEmpty { await importCopiedFiles(files) }
    }

    private func importCopiedFiles(_ urls: [URL]) async {
        let audioFiles = urls.filter { songAudioExtensions.contains($0.pathExtension.lowercased()) }
        let lyricFiles = urls.filter {
            songLyricExtensions.contains($0.pathExtension.lowercased()) && !audioFiles.contains($0)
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
            let embedded = await readEmbeddedSongInfo(dest)
            let details = resolveSongDetails(
                fileName: file.lastPathComponent, embedded: embedded,
                sidecarLyrics: lyricsText, fallbackArtist: "My Uploads"
            )
            songs.append(Song(
                id: id, title: details.title, artist: details.artist,
                source: .upload, duration: embedded.duration, lyricsText: details.lyrics,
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
        if let filePath = song.filePath {
            // Linked songs stay on disk; just stop rescans from re-adding them.
            var ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredPathsKey) ?? [])
            ignored.insert(filePath)
            UserDefaults.standard.set(Array(ignored), forKey: Self.ignoredPathsKey)
        } else if let fileName = song.fileName {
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

    // MARK: - Library folders

    /// Link every song under these folders (recursively) into the library.
    func addLibraryFolders(_ urls: [URL]) async {
        var added: [String] = []
        for url in urls {
            let path = url.standardizedFileURL.path
            if !libraryFolders.contains(path) {
                libraryFolders.append(path)
                added.append(path)
            }
        }
        UserDefaults.standard.set(libraryFolders, forKey: Self.foldersKey)
        if added.isEmpty {
            toast("That folder is already in your library — rescanning it.")
        }
        await rescanFolders(announce: true)
    }

    /// Unlink a folder and every song that came from it.
    func removeLibraryFolder(_ path: String) {
        libraryFolders.removeAll { $0 == path }
        UserDefaults.standard.set(libraryFolders, forKey: Self.foldersKey)
        let prefix = path.hasSuffix("/") ? path : path + "/"
        // Keep songs that are also covered by another (overlapping) folder.
        let others = libraryFolders.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let removed = songs.filter { song in
            guard let filePath = song.filePath, filePath.hasPrefix(prefix) else { return false }
            return !others.contains { filePath.hasPrefix($0) }
        }
        let removedIDs = Set(removed.map(\.id))
        songs.removeAll { removedIDs.contains($0.id) }
        for id in removedIDs { queue.removeAll(matching: id) }
        if let currentID, removedIDs.contains(currentID) {
            player.pause()
            self.currentID = nil
            lyricLines = []
        }
        saveUploads()
        toast("Removed folder and \(removed.count) linked song\(removed.count == 1 ? "" : "s").")
    }

    /// Add new songs found in library folders, attach newly added sidecar
    /// lyrics to existing linked songs, and drop songs whose files vanished.
    func rescanFolders(announce: Bool = true) async {
        guard !isLibraryJobRunning else {
            if announce { toast("Hang on — the library is already busy.") }
            return
        }
        isLibraryJobRunning = true
        defer {
            isLibraryJobRunning = false
            libraryActivity = nil
        }
        libraryActivity = "Scanning folders…"

        let folders = libraryFolders.map { URL(fileURLWithPath: $0) }
        let candidates: [SongFileCandidate] = await Task.detached(priority: .userInitiated) {
            var seen = Set<String>()
            return folders.flatMap(scanForSongs(in:)).filter { seen.insert($0.audio.path).inserted }
        }.value

        let ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredPathsKey) ?? [])
        let foundPaths = Set(candidates.map(\.audio.path))
        var indexByPath: [String: Int] = [:]
        for (i, song) in songs.enumerated() {
            if let path = song.filePath { indexByPath[path] = i }
        }

        // Existing linked songs: pick up sidecar lyrics added since last scan.
        var lyricsAttached = 0
        for candidate in candidates {
            guard let i = indexByPath[candidate.audio.path], songs[i].lyricsText == nil,
                  let lyricURL = candidate.lyrics, let text = readTextFile(lyricURL) else { continue }
            songs[i].lyricsText = text
            lyricsAttached += 1
        }

        // Linked songs whose file is gone (deleted/moved, or folder unmounted).
        let folderPrefixes = libraryFolders.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let missing = songs.filter { song in
            guard let path = song.filePath else { return false }
            let folderReachable = folderPrefixes.contains {
                path.hasPrefix($0) && FileManager.default.fileExists(atPath: String($0.dropLast()))
            }
            return folderReachable && !foundPaths.contains(path) && song.id != currentID
        }
        if !missing.isEmpty {
            let missingIDs = Set(missing.map(\.id))
            songs.removeAll { missingIDs.contains($0.id) }
            for id in missingIDs { queue.removeAll(matching: id) }
        }

        let newCandidates = candidates.filter {
            indexByPath[$0.audio.path] == nil && !ignored.contains($0.audio.path)
        }
        var batch: [Song] = []
        for (n, candidate) in newCandidates.enumerated() {
            if n % 25 == 0 {
                libraryActivity = "Adding songs… \(n) of \(newCandidates.count)"
            }
            let embedded = await readEmbeddedSongInfo(candidate.audio)
            let details = resolveSongDetails(
                fileName: candidate.audio.lastPathComponent, embedded: embedded,
                sidecarLyrics: candidate.lyrics.flatMap(readTextFile), fallbackArtist: "Unknown Artist"
            )
            batch.append(Song(
                id: UUID().uuidString, title: details.title, artist: details.artist,
                source: .upload, duration: embedded.duration, lyricsText: details.lyrics,
                hue: hueFromString(candidate.audio.lastPathComponent), demoKey: nil, fileName: nil,
                filePath: candidate.audio.path
            ))
            // Publish in chunks so the library fills in without re-rendering per song.
            if batch.count >= 100 {
                songs.append(contentsOf: batch)
                batch.removeAll()
            }
        }
        songs.append(contentsOf: batch)

        if !newCandidates.isEmpty || lyricsAttached > 0 || !missing.isEmpty {
            saveUploads()
        }
        if currentID != nil { buildLyrics() }

        var parts: [String] = []
        if !newCandidates.isEmpty { parts.append("added \(newCandidates.count) song\(newCandidates.count == 1 ? "" : "s")") }
        if lyricsAttached > 0 { parts.append("found lyrics for \(lyricsAttached)") }
        if !missing.isEmpty { parts.append("removed \(missing.count) missing") }
        if !parts.isEmpty {
            toast("Library folders: " + parts.joined(separator: ", ") + ".")
        } else if announce {
            toast(candidates.isEmpty
                ? "No songs found in your library folders (MP3, M4A, WAV, FLAC, MP4…)."
                : "Library folders are up to date.")
        }
    }

    // MARK: - Online lyrics (LRCLIB)

    /// Look up synced lyrics for one song. Replaces missing or plain-text
    /// lyrics; keeps existing synced LRC unless `force` is set.
    @discardableResult
    func findLyricsOnline(_ id: String, force: Bool = true, quiet: Bool = false) async -> Bool {
        guard let song = songs.first(where: { $0.id == id }) else { return false }
        do {
            guard let text = try await fetchOnlineLyrics(
                title: song.title, artist: song.artist, duration: song.duration
            ) else {
                if !quiet { toast("No online lyrics found for “\(song.title)”. Try fixing its title/artist.") }
                return false
            }
            guard let idx = songs.firstIndex(where: { $0.id == id }) else { return false }
            let newSynced = parseLrc(text).timed
            // In bulk mode, never swap the user's own lyrics for unsynced text.
            if !force, songs[idx].lyricsText != nil, !newSynced { return false }
            songs[idx].lyricsText = text
            if songs[idx].source == .upload { saveUploads() }
            if currentID == id { buildLyrics() }
            if !quiet {
                toast(newSynced ? "Synced lyrics found for “\(song.title)” 🎶"
                                : "Found plain lyrics for “\(song.title)” — adjust timing if needed.")
            }
            return true
        } catch {
            if !quiet { toast("Lyrics lookup failed: \(error.localizedDescription)") }
            return false
        }
    }

    /// Bulk lookup for every song with no lyrics (or only plain-text lyrics).
    func findMissingLyricsOnline() async {
        guard !isLibraryJobRunning else {
            toast("Hang on — the library is already busy.")
            return
        }
        isLibraryJobRunning = true
        defer {
            isLibraryJobRunning = false
            libraryActivity = nil
        }
        let targets = songs.filter { song in
            song.source == .upload && !(song.lyricsText.map { parseLrc($0).timed } ?? false)
        }.map(\.id)
        guard !targets.isEmpty else {
            toast("Every song already has synced lyrics. 🎉")
            return
        }
        var found = 0
        for (n, id) in targets.enumerated() {
            libraryActivity = "Finding lyrics… \(n + 1) of \(targets.count)"
            if await findLyricsOnline(id, force: false, quiet: true) { found += 1 }
            // Be polite to the free service.
            try? await Task.sleep(for: .milliseconds(250))
        }
        toast("Found lyrics for \(found) of \(targets.count) song\(targets.count == 1 ? "" : "s").")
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
