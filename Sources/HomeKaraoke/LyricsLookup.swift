import Foundation

/// Online lyrics lookup via LRCLIB (https://lrclib.net) — a free, open
/// database of synced (LRC) lyrics that needs no API key. Only runs when the
/// user asks for it; the request contains just the song title and artist.

struct LrclibTrack: Decodable, Equatable {
    var id: Int
    var trackName: String?
    var artistName: String?
    var duration: Double?
    var instrumental: Bool?
    var plainLyrics: String?
    var syncedLyrics: String?

    /// Synced LRC when available, otherwise plain text.
    var bestLyrics: String? {
        for text in [syncedLyrics, plainLyrics] {
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }
}

/// Pick the best search hit: must have lyrics; when the song duration is known
/// it must be within `tolerance` seconds. Synced lyrics beat plain, then the
/// closest duration wins, then LRCLIB's own ranking (array order).
func bestLrclibMatch(_ tracks: [LrclibTrack], duration: Double?, tolerance: Double = 8) -> LrclibTrack? {
    let candidates = tracks.enumerated().filter { _, track in
        guard track.instrumental != true, track.bestLyrics != nil else { return false }
        if let duration, duration > 0, let trackDuration = track.duration {
            return abs(trackDuration - duration) <= tolerance
        }
        return true
    }
    return candidates.min { a, b in
        let aSynced = a.element.syncedLyrics?.isEmpty == false
        let bSynced = b.element.syncedLyrics?.isEmpty == false
        if aSynced != bSynced { return aSynced }
        if let d = duration, let ad = a.element.duration, let bd = b.element.duration, abs(ad - bd) > 0.5 {
            return abs(ad - d) < abs(bd - d)
        }
        return a.offset < b.offset
    }?.element
}

/// LRCLIB search URL for a title and (optional, non-placeholder) artist.
func lrclibSearchURL(title: String, artist: String?) -> URL? {
    var components = URLComponents(string: "https://lrclib.net/api/search")
    var items = [URLQueryItem(name: "track_name", value: title)]
    if let artist, !artist.isEmpty, !placeholderArtists.contains(artist) {
        items.append(URLQueryItem(name: "artist_name", value: artist))
    }
    components?.queryItems = items
    return components?.url
}

enum LyricsLookupError: LocalizedError {
    case badRequest
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .badRequest: return "Could not build the lyrics search request."
        case .http(let code): return "The lyrics service answered with HTTP \(code)."
        }
    }
}

/// Search LRCLIB and return the best lyrics (LRC when available), or nil
/// when nothing matched.
func fetchOnlineLyrics(
    title: String, artist: String?, duration: Double?, session: URLSession = .shared
) async throws -> String? {
    // Strip decorations that hurt matching, e.g. "Song (Karaoke Version)".
    let cleanTitle = title
        .replacingOccurrences(
            of: #"\s*[\(\[][^\)\]]*(karaoke|instrumental|demo|version|lyrics?)[^\)\]]*[\)\]]"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        .trimmingCharacters(in: .whitespaces)
    guard let url = lrclibSearchURL(title: cleanTitle.isEmpty ? title : cleanTitle, artist: artist) else {
        throw LyricsLookupError.badRequest
    }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("HomeKaraoke/1.0 (personal home karaoke app)", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await session.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw LyricsLookupError.http(http.statusCode)
    }
    let tracks = try JSONDecoder().decode([LrclibTrack].self, from: data)
    return bestLrclibMatch(tracks, duration: duration)?.bestLyrics
}
