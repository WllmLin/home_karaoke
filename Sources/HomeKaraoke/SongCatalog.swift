import AVFoundation
import Foundation

/// Song discovery for bulk imports: recursive folder scanning, audio/lyrics
/// pairing, "Artist - Title" filename parsing, and embedded tag reading.
/// Scanning and parsing are pure so they are unit-testable without any UI.

/// Media the library accepts (AVFoundation decodes these on macOS).
let songAudioExtensions: Set<String> = [
    "mp3", "wav", "ogg", "m4a", "aac", "flac", "aiff", "aif", "caf", "mp4", "m4v", "mov", "webm",
]
/// Sidecar lyric files, in preference order (synced .lrc beats plain .txt).
let songLyricExtensions: [String] = ["lrc", "txt"]

/// Artist placeholders that should not be sent to a lyrics search.
let placeholderArtists: Set<String> = ["My Uploads", "Unknown Artist"]

struct SongFileCandidate: Equatable, Sendable {
    var audio: URL
    /// Sidecar lyrics with the same base name in the same folder, if any.
    var lyrics: URL?
}

private func lowerBase(_ url: URL) -> String {
    url.deletingPathExtension().lastPathComponent.lowercased()
}

/// Pair audio files with sidecar lyrics that share a folder and base name
/// (case-insensitive). Output is sorted by path for a stable library order.
func pairSongFiles(_ files: [URL]) -> [SongFileCandidate] {
    var lyricsByKey: [String: URL] = [:]
    for ext in songLyricExtensions.reversed() { // later (preferred) extensions overwrite
        for file in files where file.pathExtension.lowercased() == ext {
            let key = file.deletingLastPathComponent().standardizedFileURL.path + "/" + lowerBase(file)
            lyricsByKey[key] = file
        }
    }
    return files
        .filter { songAudioExtensions.contains($0.pathExtension.lowercased()) }
        .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        .map { audio in
            let key = audio.deletingLastPathComponent().standardizedFileURL.path + "/" + lowerBase(audio)
            return SongFileCandidate(audio: audio, lyrics: lyricsByKey[key])
        }
}

/// Recursively find songs under `folder`, skipping hidden files and packages.
func scanForSongs(in folder: URL) -> [SongFileCandidate] {
    guard let enumerator = FileManager.default.enumerator(
        at: folder,
        includingPropertiesForKeys: [.isRegularFileKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { return [] }

    var files: [URL] = []
    for case let url as URL in enumerator {
        let ext = url.pathExtension.lowercased()
        guard songAudioExtensions.contains(ext) || songLyricExtensions.contains(ext) else { continue }
        if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            files.append(url.standardizedFileURL)
        }
    }
    return pairSongFiles(files)
}

/// Best-effort artist/title from a file name such as "01 - Artist - Title.mp3"
/// or "SC8123-05 - Artist - Title.mp3" (common karaoke disc naming).
func parseArtistTitle(fromFileName fileName: String) -> (artist: String?, title: String) {
    var base = (fileName as NSString).deletingPathExtension
        .replacingOccurrences(of: "_", with: " ")
        .trimmingCharacters(in: .whitespaces)
    // Drop a leading track number ("01. ", "01 ", "1 - Artist - Title") without
    // eating numeric names like "99 Luftballons" or "311 - Amber".
    for pattern in [#"^\d{1,3}\.\s*"#, #"^0\d(\s*-\s*|\s+)"#, #"^\d{1,3}\s+-\s+(?=.+ - )"#] {
        if let range = base.range(of: pattern, options: .regularExpression) {
            let rest = base[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { base = rest }
            break
        }
    }
    let parts = base.components(separatedBy: " - ")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }

    if parts.count >= 2 {
        return (parts[parts.count - 2], parts[parts.count - 1])
    }
    let title = base.replacingOccurrences(of: #"\s*-+\s*"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
    return (nil, title.isEmpty ? "Untitled Song" : title)
}

struct EmbeddedSongInfo {
    var title: String?
    var artist: String?
    /// Lyrics stored in the file's tags (ID3 USLT / iTunes ©lyr), if any.
    var lyrics: String?
    var duration: Double?
}

private func nonEmpty(_ s: String?) -> String? {
    guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    return t
}

/// Read title/artist/lyrics tags and duration. Missing pieces stay nil.
func readEmbeddedSongInfo(_ url: URL) async -> EmbeddedSongInfo {
    let asset = AVURLAsset(url: url)
    var info = EmbeddedSongInfo()

    if let duration = try? await asset.load(.duration) {
        let seconds = CMTimeGetSeconds(duration)
        if seconds.isFinite, seconds > 0 { info.duration = seconds }
    }
    if let common = try? await asset.load(.commonMetadata) {
        for item in common {
            switch item.commonKey {
            case .commonKeyTitle? where info.title == nil:
                info.title = nonEmpty(try? await item.load(.stringValue))
            case .commonKeyArtist? where info.artist == nil:
                info.artist = nonEmpty(try? await item.load(.stringValue))
            default:
                break
            }
        }
    }
    if let all = try? await asset.load(.metadata) {
        let lyricIDs: Set<AVMetadataIdentifier> = [.id3MetadataUnsynchronizedLyric, .iTunesMetadataLyrics]
        for item in all where item.identifier.map(lyricIDs.contains) == true {
            if let text = nonEmpty(try? await item.load(.stringValue)) {
                info.lyrics = text
                break
            }
        }
    }
    return info
}

/// Title/artist/lyrics for a new library entry: tags win, then the file name,
/// then the fallback artist. Sidecar lyrics win over embedded ones.
func resolveSongDetails(
    fileName: String, embedded: EmbeddedSongInfo, sidecarLyrics: String?, fallbackArtist: String
) -> (title: String, artist: String, lyrics: String?) {
    let parsed = parseArtistTitle(fromFileName: fileName)
    let title = embedded.title ?? parsed.title
    let artist = embedded.artist ?? parsed.artist ?? fallbackArtist
    return (title, artist, nonEmpty(sidecarLyrics) ?? embedded.lyrics)
}
