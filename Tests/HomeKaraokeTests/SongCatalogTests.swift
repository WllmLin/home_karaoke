import Foundation
import Testing
@testable import HomeKaraoke

@Suite struct SongCatalogTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hk-scan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func touch(_ url: URL, _ text: String = "x") throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func scanFindsNestedSongsAndPairsSidecarLyrics() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try touch(root.appendingPathComponent("Abba - Song A.mp3"))
        try touch(root.appendingPathComponent("abba - song a.LRC"), "[00:01.00]Hi")
        try touch(root.appendingPathComponent("Abba - Song A.txt"), "plain")
        try touch(root.appendingPathComponent("Disc 2/Track.m4a"))
        try touch(root.appendingPathComponent("Disc 2/Other.lrc")) // unmatched
        try touch(root.appendingPathComponent("Disc 3/Track.lrc")) // same base, other folder
        try touch(root.appendingPathComponent(".hidden/Secret.mp3"))
        try touch(root.appendingPathComponent("cover.jpg"))

        let found = scanForSongs(in: root)
        #expect(found.map(\.audio.lastPathComponent) == ["Abba - Song A.mp3", "Track.m4a"])
        #expect(found[0].lyrics?.lastPathComponent == "abba - song a.LRC") // .lrc beats .txt
        #expect(found[1].lyrics == nil)
    }

    @Test func scanOfMissingFolderIsEmpty() {
        #expect(scanForSongs(in: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")).isEmpty)
    }

    @Test func parsesArtistAndTitleFromCommonFileNames() {
        let cases: [(String, String?, String)] = [
            ("Queen - Bohemian Rhapsody.mp3", "Queen", "Bohemian Rhapsody"),
            ("01 - Queen - Bohemian Rhapsody.mp3", "Queen", "Bohemian Rhapsody"),
            ("SC8123-05 - Queen - Bohemian Rhapsody.mp3", "Queen", "Bohemian Rhapsody"),
            ("03. Yesterday.m4a", nil, "Yesterday"),
            ("07 Yesterday.m4a", nil, "Yesterday"),
            ("99 Luftballons.mp3", nil, "99 Luftballons"),
            ("311 - Amber.mp3", "311", "Amber"),
            ("my_cool_song.wav", nil, "my cool song"),
            ("my-song.mp3", nil, "my song"),
        ]
        for (file, artist, title) in cases {
            let parsed = parseArtistTitle(fromFileName: file)
            #expect(parsed.artist == artist, "artist for \(file)")
            #expect(parsed.title == title, "title for \(file)")
        }
    }

    @Test func tagsBeatFileNameAndSidecarBeatsEmbeddedLyrics() {
        let tagged = resolveSongDetails(
            fileName: "Wrong - Name.mp3",
            embedded: EmbeddedSongInfo(title: "Real Title", artist: "Real Artist", lyrics: "embedded"),
            sidecarLyrics: "[00:01.00]sidecar", fallbackArtist: "Unknown Artist"
        )
        #expect(tagged.title == "Real Title")
        #expect(tagged.artist == "Real Artist")
        #expect(tagged.lyrics == "[00:01.00]sidecar")

        let untagged = resolveSongDetails(
            fileName: "Just A Title.mp3", embedded: EmbeddedSongInfo(lyrics: "embedded"),
            sidecarLyrics: "  \n", fallbackArtist: "Unknown Artist"
        )
        #expect(untagged.title == "Just A Title")
        #expect(untagged.artist == "Unknown Artist")
        #expect(untagged.lyrics == "embedded")
    }

    @Test func embeddedInfoReadsDurationFromRealAudio() async throws {
        let song = try #require(demoSongs.first)
        let url = try demoAudioURL(forKey: try #require(song.demoKey))
        let info = await readEmbeddedSongInfo(url)
        #expect(abs((info.duration ?? 0) - (song.duration ?? 0)) < 1)
        #expect(info.lyrics == nil)
    }

    @Test func songsSavedBeforeLinkingStillDecode() throws {
        let json = #"[{"id":"a","title":"T","artist":"A","source":"upload","hue":10,"fileName":"a.mp3"}]"#
        let songs = try JSONDecoder().decode([Song].self, from: Data(json.utf8))
        #expect(songs.first?.filePath == nil)
        #expect(songs.first?.isLinked == false)
    }
}

@Suite struct LyricsLookupTests {
    private let sample = #"""
    [
      {"id":1,"trackName":"Song","artistName":"A","duration":300,"instrumental":false,
       "plainLyrics":"far off","syncedLyrics":"[00:01.00]far off"},
      {"id":2,"trackName":"Song","artistName":"A","duration":181,"instrumental":false,
       "plainLyrics":"plain only","syncedLyrics":null},
      {"id":3,"trackName":"Song","artistName":"A","duration":184,"instrumental":false,
       "plainLyrics":"close","syncedLyrics":"[00:01.00]close"},
      {"id":4,"trackName":"Song","artistName":"A","duration":180,"instrumental":true,
       "plainLyrics":null,"syncedLyrics":null}
    ]
    """#

    private func tracks() throws -> [LrclibTrack] {
        try JSONDecoder().decode([LrclibTrack].self, from: Data(sample.utf8))
    }

    @Test func prefersSyncedLyricsWithinDurationTolerance() throws {
        let best = bestLrclibMatch(try tracks(), duration: 180)
        #expect(best?.id == 3)
        #expect(best?.bestLyrics == "[00:01.00]close")
    }

    @Test func fallsBackToPlainWhenNoSyncedMatchFits() throws {
        let onlyPlain = try tracks().filter { $0.id != 3 }
        #expect(bestLrclibMatch(onlyPlain, duration: 180)?.id == 2)
    }

    @Test func unknownDurationKeepsServiceRankingAmongSynced() throws {
        #expect(bestLrclibMatch(try tracks(), duration: nil)?.id == 1)
    }

    @Test func noUsableHitsGivesNil() throws {
        #expect(bestLrclibMatch(try tracks(), duration: 30) == nil)
        #expect(bestLrclibMatch([], duration: nil) == nil)
    }

    @Test func searchURLSkipsPlaceholderArtists() throws {
        let withArtist = try #require(lrclibSearchURL(title: "Rock & Roll", artist: "Some Band"))
        let query = try #require(URLComponents(url: withArtist, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "track_name", value: "Rock & Roll")))
        #expect(query.contains(URLQueryItem(name: "artist_name", value: "Some Band")))

        let placeholder = try #require(lrclibSearchURL(title: "X", artist: "Unknown Artist"))
        #expect(!placeholder.absoluteString.contains("artist_name"))
    }
}
