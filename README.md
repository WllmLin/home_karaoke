# HomeKaraoke

Native macOS karaoke app for at home — a player, synced lyrics, an "Up Next"
queue, and a local song library. Built with SwiftUI + AVFoundation as a Swift
Package; no Xcode project and no third-party dependencies.

## Run it

Requires macOS 14+ and a Swift toolchain (Xcode or the Command Line Tools).

```bash
swift run                # build + launch the app
./scripts/build-app.sh   # build a double-clickable HomeKaraoke.app
open HomeKaraoke.app
swift test               # unit tests (LRC parser, queue, demo synth, mic mix)
```

## What works today

- **Song library** — 3 built-in demo songs (audio synthesized as WAV backing
  tracks, original demo lyrics) plus your own imports. Search by title/artist.
- **Imports** — drag & drop (or "＋ Add songs") MP3/WAV/MP4 files. Drop a
  matching `.lrc` with the same filename (e.g. `my-song.mp3` + `my-song.lrc`)
  for synced lyrics; a plain `.txt` is spread across the song as a fallback.
  Imports are copied to `~/Library/Application Support/HomeKaraoke/Songs/`
  (indexed by `library.json` alongside), so they survive a relaunch.
- **Library folders** — "📁 Add folder" (or drop a folder) links a whole
  music/karaoke collection: subfolders are scanned, files are played in
  place (nothing copied), and a same-named `.lrc`/`.txt` next to each song is
  paired automatically. Folders are rescanned on launch and with "↻ Rescan"
  (new songs added, new `.lrc` files attached, deleted files dropped).
  Removing a linked song or folder never deletes files on disk.
- **Smart metadata** — title/artist come from the file's tags, else from
  `Artist - Title` file names (track numbers and karaoke disc codes like
  `SC8123-05 - Artist - Title` are handled). Lyrics embedded in tags
  (ID3 USLT / iTunes) are used when there is no sidecar file.
- **Online lyrics** — "🔎 Find lyrics online" (player pane or right-click a
  song) fetches synced LRC lyrics from [LRCLIB](https://lrclib.net), a free
  open lyrics database (no API key), matching on title, artist and duration.
  "🔎 Find missing lyrics" does the whole library. Lookups only run when you
  click; only title and artist are sent.
- **Player** — play/pause, seek, prev/next, volume, playback speed.
- **Mic mixing** — live microphone monitor mixed with the backing track:
  on/off + mute, input-device picker, live level meter, and mic volume
  (with boost), echo (amount + time), and reverb sliders. Settings and the
  chosen input are remembered across relaunches, and the mic restarts on
  launch if it was left on (permission permitting). First use asks for
  microphone access; if denied, the panel links to System Settings. Use
  headphones or keep the mic away from speakers to avoid feedback. A
  compact mic control (mute, level, volume) is also on the stage screen.
- **Synced lyrics** — active-line highlighting with auto-scroll, click a line
  to seek, a lyric-timing offset slider (±5s) for misaligned files, and a
  lyric size control.
- **Queue** — "+ Queue" on any song; reorder (↑/↓), remove, clear. Songs
  auto-advance: queue first, then library order.
- **Stage (TV) mode** — big current/next lyric lines for a TV or projector,
  with fullscreen. Toggle with the button or `S`, exit with `Esc`.
- **Shortcuts** — `Space` play/pause, `←`/`→` seek 5s, `N` next, `P` prev,
  `S` stage, `M` mic mute (or turn the mic on).

## Architecture

```text
Package.swift                             SwiftPM manifest (macOS 14+, no deps)
Sources/HomeKaraoke/HomeKaraokeApp.swift  @main app + window
Sources/HomeKaraoke/ContentView.swift     Library / queue panes, drop, shortcuts
Sources/HomeKaraoke/PlayerView.swift      Player pane, lyrics list, stage view
Sources/HomeKaraoke/Models.swift          Song, LyricLine, QueueManager
Sources/HomeKaraoke/LRCParser.swift       LRC parser + plain-text fallback
Sources/HomeKaraoke/PlayerEngine.swift    AVPlayer wrapper (published state)
Sources/HomeKaraoke/MicMixerEngine.swift  AVAudioEngine mic monitor: gain/echo/reverb, meter, devices
Sources/HomeKaraoke/MicMixerView.swift    Mic panel, level meter, compact stage mic control
Sources/HomeKaraoke/LibraryStore.swift    App state, imports, library folders, persistence
Sources/HomeKaraoke/SongCatalog.swift     Folder scan, lyric pairing, filename/tag metadata
Sources/HomeKaraoke/LyricsLookup.swift    LRCLIB synced-lyrics search + best-match pick
Sources/HomeKaraoke/DemoSongs.swift       Demo catalogue + WAV backing-track synth
Tests/HomeKaraokeTests/                   Swift Testing unit tests
scripts/build-app.sh                      Packages the binary as HomeKaraoke.app
```

Key design seams, so the next features slot in without a rewrite:

- **`PlayerEngine` published state** (`isPlaying`, `currentTime`, `onEnded`, …)
  decouples playback from the UI, and `MicMixerEngine` runs alongside it
  (mic → gain → echo → reverb → speakers) so voice and backing track mix at
  the output without either engine touching the other. A pitch scorer or
  recorder can observe/tap these two objects next.
- **Song providers**: the library merges demo songs (`DemoSongs.swift`) with
  copied imports and folder-linked songs (`Song.filePath`, `LibraryStore.swift`). A future server-hosted library only
  needs to produce `[Song]` plus an audio URL — see `resolveAudioURL`.
- **Lyrics pipeline**: everything funnels through `toLyricLines()` →
  `[LyricLine]`, so word-level timing (enhanced LRC) can extend
  `LRCParser.swift` without changing the renderer.

## Suggested next steps

1. **Recording** — capture the mixed output to a file and offer share/export
   of each performance.
2. **Pitch scoring** — autocorrelation pitch detection (e.g. YIN) on the mic
   stream, compared against a guide melody per lyric line.
3. **Server library** — a small API (`GET /songs`, audio + `.lrc` URLs)
   behind the song-provider seam for a shared household catalogue.
4. **Video/karaoke files** — show MP4 uploads in a video stage view and
   support CDG/MP3+G or embedded lyric tracks.
