import Foundation

/// Shared domain types for HomeKaraoke.

enum SongSource: String, Codable {
    case demo
    case upload
}

struct Song: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var artist: String
    var source: SongSource
    /// Seconds, when known (demo songs know upfront; uploads after metadata loads).
    var duration: Double?
    /// Raw .lrc (or plain text) lyrics, when available.
    var lyricsText: String?
    /// Hue 0-360 used to render the generated cover gradient.
    var hue: Double
    /// Demo songs synthesize their audio on demand; uploads resolve from disk.
    var demoKey: String?
    /// Uploads only: file name inside the app's Songs folder.
    var fileName: String?
    /// Songs linked from a library folder: absolute path, played in place (not copied).
    var filePath: String?

    var isLinked: Bool { filePath != nil }
}

struct LyricLine: Equatable {
    /// Start time in seconds.
    var time: Double
    var text: String
}

struct ParsedLyrics {
    var meta: [String: String]
    var lines: [LyricLine]
    /// True when lines carry real timestamps (LRC), false for spread plain text.
    var timed: Bool
}

/// Ordered "Up Next" queue of song ids. Pure logic — unit-testable without any UI.
struct QueueManager: Equatable {
    private(set) var items: [String] = []

    var length: Int { items.count }
    var isEmpty: Bool { items.isEmpty }

    mutating func enqueue(_ id: String) {
        items.append(id)
    }

    /// Insert so it plays immediately after the current song.
    mutating func enqueueNext(_ id: String) {
        items.insert(id, at: 0)
    }

    /// Remove and return the next song id, if any.
    mutating func shiftNext() -> String? {
        guard !items.isEmpty else { return nil }
        return items.removeFirst()
    }

    func peek() -> String? {
        items.first
    }

    mutating func removeAt(_ index: Int) {
        guard items.indices.contains(index) else { return }
        items.remove(at: index)
    }

    mutating func move(from: Int, to: Int) {
        guard items.indices.contains(from), items.indices.contains(to), from != to else { return }
        let item = items.remove(at: from)
        items.insert(item, at: to)
    }

    mutating func clear() {
        items = []
    }

    mutating func removeAll(matching id: String) {
        for i in items.indices.reversed() where items[i] == id {
            items.remove(at: i)
        }
    }
}
