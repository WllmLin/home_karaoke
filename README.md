# HomeKaraoke

Self-hosted karaoke tool for at home — a browser app backbone with a player,
synced lyrics, an "Up Next" queue, and a local song library.

## Run it

Requires [Node.js](https://nodejs.org) 18+.

```bash
npm install
npm run dev      # dev server → http://localhost:5173
npm run build    # type-check + production build into dist/
npm run preview  # serve the production build
npm test         # unit tests (LRC parser, queue)
```

## What works today

- **Song library** — 3 built-in demo songs (audio synthesized in the browser,
  original demo lyrics) plus your own uploads. Search by title/artist.
- **Uploads** — drag & drop (or "＋ Add songs") MP3/WAV/MP4 files. Drop a
  matching `.lrc` with the same filename (e.g. `my-song.mp3` + `my-song.lrc`)
  for synced lyrics; a plain `.txt` is spread across the song as a fallback.
  Uploads persist in IndexedDB, so they survive a refresh.
- **Player** — play/pause, seek, prev/next, volume, playback speed.
- **Synced lyrics** — active-line highlighting with auto-scroll, click a line
  to seek, a lyric-timing offset slider (±5s) for misaligned files, and a
  lyric size control.
- **Queue** — "+ Queue" on any song; reorder (↑/↓), remove, clear. Songs
  auto-advance: queue first, then library order.
- **Stage (TV) mode** — big current/next lyric lines for a TV or projector,
  with fullscreen. Toggle with the button, `S`, exit with `Esc`.
- **Shortcuts** — `Space` play/pause, `←`/`→` seek 5s, `N` next, `P` prev, `S` stage.

## Architecture (the backbone)

```text
index.html            Static page skeleton (header, library, stage, queue)
src/main.ts           App wiring: state, rendering, event handlers
src/types.ts          Domain types (Song, LyricLine, StoredSong…)
src/lib/lrc.ts        LRC parser + plain-text fallback + active-line search
src/lib/player.ts     PlayerEngine — typed events around one <audio> element
src/lib/queue.ts      QueueManager — pure "Up Next" ordering logic
src/lib/db.ts         IndexedDB persistence for uploaded audio + lyrics
src/lib/demo.ts       Demo catalogue + in-browser WAV backing-track synth
src/lib/*.test.ts     Vitest unit tests for the pure modules
```

Key design seams, so the next features slot in without a rewrite:

- **`PlayerEngine` events** (`play`, `timeupdate`, `ended`, …) decouple
  playback from the UI. A mic mixer, pitch scorer, or visualizer subscribes
  here instead of touching the `<audio>` element.
- **Song providers**: the library merges demo songs (`lib/demo.ts`) with
  IndexedDB uploads (`lib/db.ts`). A future server-hosted library only needs
  to produce `Song[]` plus an audio URL — see `resolveAudioUrl` in `main.ts`.
- **Lyrics pipeline**: everything funnels through `toLyricLines()` →
  `LyricLine[]`, so word-level timing (enhanced LRC) can extend `lib/lrc.ts`
  without changing the renderer.

## Suggested next steps

1. **Mic input + mixing** — `getUserMedia` → Web Audio graph (gain, echo,
   reverb) mixed alongside `PlayerEngine`; add a mic volume slider.
2. **Recording** — capture the mixed output with `MediaRecorder` and offer a
   download/share of each performance.
3. **Pitch scoring** — autocorrelation pitch detection (e.g. YIN) on the mic
   stream, compared against a guide melody per lyric line.
4. **Server library** — a small API (`GET /songs`, audio + `.lrc` URLs)
   behind the song-provider seam for a shared household catalogue.
5. **Video/karaoke files** — render MP4 uploads in a `<video>` stage and
   support CDG/MP3+G or embedded lyric tracks.
