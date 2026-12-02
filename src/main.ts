import "./style.css";
import type { LyricLine, Song, StoredSong } from "./types";
import { DEMO_SONGS, getDemoAudioUrl } from "./lib/demo";
import { deleteStoredSong, getAllStoredSongs, getStoredSong, putStoredSong } from "./lib/db";
import { findActiveIndex, formatTime, toLyricLines } from "./lib/lrc";
import { PlayerEngine } from "./lib/player";
import { QueueManager } from "./lib/queue";

/* ---------------- DOM helpers & state ---------------- */

function $<T extends HTMLElement>(selector: string): T {
  const el = document.querySelector<T>(selector);
  if (!el) throw new Error(`Missing element: ${selector}`);
  return el;
}

const els = {
  search: $<HTMLInputElement>("#search-input"),
  uploadInput: $<HTMLInputElement>("#upload-input"),
  lrcInput: $<HTMLInputElement>("#lrc-input"),
  stageToggle: $<HTMLButtonElement>("#stage-toggle"),
  songList: $<HTMLUListElement>("#song-list"),
  libraryCount: $("#library-count"),
  libraryEmpty: $<HTMLParagraphElement>("#library-empty"),
  npEmpty: $("#now-playing-empty"),
  np: $("#now-playing"),
  npCover: $("#np-cover"),
  npTitle: $("#np-title"),
  npArtist: $("#np-artist"),
  npStatus: $("#np-status"),
  timeCurrent: $("#time-current"),
  timeDuration: $("#time-duration"),
  progress: $<HTMLInputElement>("#progress"),
  btnPrev: $<HTMLButtonElement>("#btn-prev"),
  btnPlay: $<HTMLButtonElement>("#btn-play"),
  btnNext: $<HTMLButtonElement>("#btn-next"),
  volume: $<HTMLInputElement>("#volume"),
  rate: $<HTMLSelectElement>("#rate"),
  lyricOffset: $<HTMLInputElement>("#lyric-offset"),
  lyricOffsetValue: $("#lyric-offset-value"),
  lyricSize: $<HTMLInputElement>("#lyric-size"),
  lyricsBox: $("#lyrics-box"),
  lyricsList: $<HTMLOListElement>("#lyrics-list"),
  stageCurrent: $("#stage-current"),
  stageNext: $("#stage-next"),
  queueList: $<HTMLOListElement>("#queue-list"),
  queueEmpty: $<HTMLParagraphElement>("#queue-empty"),
  queueClear: $<HTMLButtonElement>("#queue-clear"),
  dropzone: $("#dropzone"),
  toast: $("#toast"),
  audio: $<HTMLAudioElement>("#audio"),
};

const player = new PlayerEngine(els.audio);
const queue = new QueueManager();

let songs: Song[] = [...DEMO_SONGS];
let currentId: string | null = null;
let history: string[] = [];
let lyricLines: LyricLine[] = [];
let activeIndex = -2;
let lyricOffset = 0;
let scrubbing = false;
const blobUrls = new Map<string, string>();

const currentSong = (): Song | undefined => songs.find((s) => s.id === currentId);
const coverGradient = (hue: number): string =>
  `linear-gradient(135deg, hsl(${hue} 85% 55%), hsl(${(hue + 60) % 360} 85% 45%))`;

let toastTimer: number | undefined;
function toast(message: string): void {
  els.toast.textContent = message;
  els.toast.hidden = false;
  window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => {
    els.toast.hidden = true;
  }, 3400);
}

function setStatus(message: string, isError = false): void {
  els.npStatus.textContent = message;
  els.npStatus.classList.toggle("np-status--error", isError);
}

/* ---------------- Library ---------------- */

function makeButton(label: string, action: string, title: string, extra = ""): HTMLButtonElement {
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = `icon-btn ${extra}`.trim();
  btn.dataset.action = action;
  btn.title = title;
  btn.setAttribute("aria-label", title);
  btn.textContent = label;
  return btn;
}

function renderLibrary(): void {
  const q = els.search.value.trim().toLowerCase();
  const visible = songs.filter(
    (s) => !q || s.title.toLowerCase().includes(q) || s.artist.toLowerCase().includes(q),
  );
  els.libraryCount.textContent = `${visible.length} of ${songs.length} songs`;
  els.libraryEmpty.hidden = visible.length > 0;
  els.songList.textContent = "";

  for (const song of visible) {
    const li = document.createElement("li");
    li.className = "song" + (song.id === currentId ? " song--active" : "");
    li.dataset.id = song.id;

    const cover = document.createElement("div");
    cover.className = "song__cover";
    cover.style.background = coverGradient(song.hue);
    cover.textContent = "♪";

    const body = document.createElement("div");
    const title = document.createElement("div");
    title.className = "song__title";
    title.textContent = song.title;
    const meta = document.createElement("div");
    meta.className = "song__meta";
    const badge = document.createElement("span");
    badge.className = `badge badge--${song.source}`;
    badge.textContent = song.source === "demo" ? "Demo" : "Upload";
    const metaText = document.createElement("span");
    metaText.textContent = `${song.artist}${song.duration ? ` · ${formatTime(song.duration)}` : ""}${song.lyricsText ? " · ♫ lyrics" : ""}`;
    meta.append(badge, metaText);
    body.append(title, meta);

    const actions = document.createElement("div");
    actions.className = "song__actions";
    actions.append(
      makeButton("▶", "play", `Play ${song.title}`),
      makeButton("+ Queue", "queue", `Add ${song.title} to queue`),
    );
    if (song.source === "upload") {
      actions.append(makeButton("🗑", "delete", `Delete ${song.title}`, "icon-btn--danger"));
    }
    li.append(cover, body, actions);
    els.songList.append(li);
  }
}

/* ---------------- Lyrics ---------------- */

function buildLyrics(song: Song): void {
  const duration = player.duration || song.duration || 0;
  lyricLines = toLyricLines(song.lyricsText, duration);
  activeIndex = -2;
  els.lyricsList.textContent = "";
  if (lyricLines.length === 0) {
    const li = document.createElement("li");
    li.textContent = "No lyrics yet — use “Attach .lrc lyrics” above, then sing along!";
    els.lyricsList.append(li);
    els.stageCurrent.textContent = "♪ Sing along ♪";
    els.stageNext.textContent = "";
    return;
  }
  for (const [i, line] of lyricLines.entries()) {
    const li = document.createElement("li");
    li.dataset.index = String(i);
    li.textContent = line.text || "♪";
    els.lyricsList.append(li);
  }
  syncLyrics(true);
}

function syncLyrics(force = false): void {
  if (lyricLines.length === 0) return;
  const idx = findActiveIndex(lyricLines, player.currentTime + lyricOffset);
  if (!force && idx === activeIndex) return;
  activeIndex = idx;
  const children = els.lyricsList.children;
  for (let i = 0; i < children.length; i++) {
    const el = children[i] as HTMLElement;
    el.classList.toggle("is-active", i === idx);
    el.classList.toggle("is-next", i === idx + 1);
    el.classList.toggle("is-done", i < idx);
  }
  els.stageCurrent.textContent = idx >= 0 ? lyricLines[idx].text || "♪" : "🎤 Get ready…";
  els.stageNext.textContent = lyricLines[idx + 1]?.text ?? "";
  if (idx >= 0) {
    (children[idx] as HTMLElement).scrollIntoView({ block: "center", behavior: "smooth" });
  }
}

/* ---------------- Playback ---------------- */

async function resolveAudioUrl(song: Song): Promise<string> {
  if (song.source === "demo") {
    if (!song.demoKey) throw new Error("Demo song is missing its audio key.");
    return getDemoAudioUrl(song.demoKey);
  }
  const cached = blobUrls.get(song.id);
  if (cached) return cached;
  const stored = await getStoredSong(song.id);
  if (!stored) throw new Error("Uploaded audio was not found in this browser.");
  const url = URL.createObjectURL(stored.audio);
  blobUrls.set(song.id, url);
  return url;
}

async function playSong(id: string, opts: { pushHistory?: boolean } = {}): Promise<void> {
  const song = songs.find((s) => s.id === id);
  if (!song) return;
  if (opts.pushHistory !== false && currentId && currentId !== id) history.push(currentId);
  currentId = id;

  els.npEmpty.hidden = true;
  els.np.hidden = false;
  els.npTitle.textContent = song.title;
  els.npArtist.textContent = song.artist;
  els.npCover.style.background = coverGradient(song.hue);
  setStatus("Loading…");
  renderLibrary();
  buildLyrics(song);

  try {
    const url = await resolveAudioUrl(song);
    player.load(url);
    player.setVolume(Number(els.volume.value) / 100);
    player.setRate(Number(els.rate.value));
    await player.play();
    setStatus("Now playing — grab the mic! 🎤");
  } catch (err) {
    // Autoplay policies can reject play(); the song stays cued for a manual tap.
    const detail = err instanceof Error ? err.message : "";
    setStatus(detail ? `Could not start audio: ${detail}` : "Ready — press ▶ to play.", Boolean(detail));
  }
}

function syncTransportUi(): void {
  els.btnPlay.textContent = player.playing ? "⏸" : "▶";
  els.timeCurrent.textContent = formatTime(player.currentTime);
  els.timeDuration.textContent = formatTime(player.duration);
  if (!scrubbing && player.duration > 0) {
    els.progress.value = String(Math.round((player.currentTime / player.duration) * 1000));
  }
}

function playNext(fromEnded = false): void {
  const queued = queue.shiftNext();
  if (queued) {
    void playSong(queued);
    return;
  }
  if (!currentId) return;
  const idx = songs.findIndex((s) => s.id === currentId);
  const next = songs[idx + 1];
  if (next) {
    void playSong(next.id);
  } else if (fromEnded) {
    setStatus("That was the last song — queue another one! 🎉");
    syncTransportUi();
  }
}

function playPrev(): void {
  if (player.currentTime > 3) {
    player.seek(0);
    syncLyrics(true);
    return;
  }
  const prev = history.pop();
  if (prev) void playSong(prev, { pushHistory: false });
}

/* ---------------- Queue UI ---------------- */

function renderQueue(): void {
  els.queueList.textContent = "";
  els.queueEmpty.hidden = queue.length > 0;
  queue.items.forEach((id, i) => {
    const song = songs.find((s) => s.id === id);
    const li = document.createElement("li");
    li.className = "queue-item";
    li.dataset.index = String(i);
    const num = document.createElement("span");
    num.className = "queue-item__num";
    num.textContent = String(i + 1);
    const body = document.createElement("div");
    const title = document.createElement("div");
    title.className = "queue-item__title";
    title.textContent = song?.title ?? "Unknown song";
    const artist = document.createElement("div");
    artist.className = "queue-item__artist";
    artist.textContent = song?.artist ?? "";
    body.append(title, artist);
    const actions = document.createElement("div");
    actions.className = "queue-item__actions";
    actions.append(
      makeButton("↑", "up", "Move up"),
      makeButton("↓", "down", "Move down"),
      makeButton("✕", "remove", "Remove from queue"),
    );
    li.append(num, body, actions);
    els.queueList.append(li);
  });
}

/* ---------------- Uploads ---------------- */

const AUDIO_EXT = /\.(mp3|wav|ogg|m4a|aac|flac|mp4|webm)$/i;
const LYRIC_EXT = /\.(lrc|txt)$/i;
const baseName = (name: string): string => name.replace(/\.[^.]+$/, "").toLowerCase();

function prettifyTitle(fileName: string): string {
  const base = fileName.replace(/\.[^.]+$/, "").replace(/[_-]+/g, " ").trim();
  return base ? base.replace(/\b\w/g, (c) => c.toUpperCase()) : "Untitled Song";
}

function hueFromString(s: string): number {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) % 360;
  return h;
}

function probeDuration(blob: Blob): Promise<number | undefined> {
  return new Promise((resolve) => {
    const url = URL.createObjectURL(blob);
    const probe = new Audio();
    const done = (v: number | undefined): void => {
      URL.revokeObjectURL(url);
      resolve(v);
    };
    const timer = window.setTimeout(() => done(undefined), 4000);
    probe.addEventListener("loadedmetadata", () => {
      window.clearTimeout(timer);
      done(Number.isFinite(probe.duration) ? probe.duration : undefined);
    });
    probe.addEventListener("error", () => {
      window.clearTimeout(timer);
      done(undefined);
    });
    probe.src = url;
  });
}

async function handleFiles(fileList: FileList | File[]): Promise<void> {
  const files = [...fileList];
  const audioFiles = files.filter((f) => f.type.startsWith("audio/") || f.type.startsWith("video/") || AUDIO_EXT.test(f.name));
  const lyricFiles = files.filter((f) => LYRIC_EXT.test(f.name) && !audioFiles.includes(f));

  if (audioFiles.length === 0) {
    // Lyrics-only drop attaches to the current song when there is exactly one file.
    if (lyricFiles.length === 1 && currentSong()) {
      await attachLyricsText(await lyricFiles[0].text());
    } else {
      toast("No audio files found. Drop an MP3/WAV/MP4 (plus an optional matching .lrc).");
    }
    return;
  }

  const lyricByBase = new Map<string, File>();
  for (const f of lyricFiles) lyricByBase.set(baseName(f.name), f);
  // Convenience: one song + one differently-named lyric file still pair up.
  const fallbackLyric = audioFiles.length === 1 && lyricFiles.length === 1 ? lyricFiles[0] : undefined;

  let added = 0;
  for (const file of audioFiles) {
    try {
      const lyricFile = lyricByBase.get(baseName(file.name)) ?? fallbackLyric;
      const lyricsText = lyricFile ? await lyricFile.text() : undefined;
      const duration = await probeDuration(file);
      const stored: StoredSong = {
        id: crypto.randomUUID(),
        title: prettifyTitle(file.name),
        artist: "My Uploads",
        audio: file,
        lyricsText,
        hue: hueFromString(file.name),
        createdAt: Date.now(),
      };
      await putStoredSong(stored);
      songs.push({
        id: stored.id,
        title: stored.title,
        artist: stored.artist,
        source: "upload",
        duration,
        lyricsText: stored.lyricsText,
        hue: stored.hue,
      });
      added++;
    } catch {
      toast(`Could not save “${file.name}” — browser storage may be full or unavailable.`);
    }
  }
  renderLibrary();
  if (added > 0) toast(`Added ${added} song${added === 1 ? "" : "s"} to your library. Press ▶ to sing!`);
}

async function attachLyricsText(text: string): Promise<void> {
  const song = currentSong();
  if (!song) {
    toast("Play a song first, then attach its lyrics.");
    return;
  }
  song.lyricsText = text;
  if (song.source === "upload") {
    const stored = await getStoredSong(song.id).catch(() => undefined);
    if (stored) await putStoredSong({ ...stored, lyricsText: text }).catch(() => undefined);
  }
  buildLyrics(song);
  renderLibrary();
  toast("Lyrics attached — they will highlight as the song plays.");
}

async function deleteSong(id: string): Promise<void> {
  const song = songs.find((s) => s.id === id);
  if (!song || song.source !== "upload") return;
  await deleteStoredSong(id).catch(() => undefined);
  const url = blobUrls.get(id);
  if (url) URL.revokeObjectURL(url);
  blobUrls.delete(id);
  songs = songs.filter((s) => s.id !== id);
  for (let i = queue.length - 1; i >= 0; i--) {
    if (queue.items[i] === id) queue.removeAt(i);
  }
  if (currentId === id) {
    player.pause();
    currentId = null;
    els.np.hidden = true;
    els.npEmpty.hidden = false;
  }
  renderLibrary();
  toast(`Removed “${song.title}” from your library.`);
}

/* ---------------- Wiring ---------------- */

function toggleStageMode(): void {
  const on = document.body.classList.toggle("stage-mode");
  els.stageToggle.setAttribute("aria-pressed", String(on));
  els.stageToggle.textContent = on ? "📺 Exit stage" : "📺 Stage mode";
  if (on) void document.documentElement.requestFullscreen?.().catch(() => undefined);
}

function wireEvents(): void {
  els.songList.addEventListener("click", (e) => {
    const btn = (e.target as HTMLElement).closest<HTMLButtonElement>("button[data-action]");
    const li = (e.target as HTMLElement).closest<HTMLElement>("li[data-id]");
    if (!li?.dataset.id) return;
    const id = li.dataset.id;
    if (!btn) {
      void playSong(id);
      return;
    }
    if (btn.dataset.action === "play") void playSong(id);
    else if (btn.dataset.action === "queue") {
      queue.enqueue(id);
      toast("Added to Up Next 🎶");
    } else if (btn.dataset.action === "delete") void deleteSong(id);
  });

  els.queueList.addEventListener("click", (e) => {
    const btn = (e.target as HTMLElement).closest<HTMLButtonElement>("button[data-action]");
    const li = (e.target as HTMLElement).closest<HTMLElement>("li[data-index]");
    if (!btn || !li) return;
    const i = Number(li.dataset.index);
    if (btn.dataset.action === "up") queue.move(i, i - 1);
    else if (btn.dataset.action === "down") queue.move(i, i + 1);
    else if (btn.dataset.action === "remove") queue.removeAt(i);
  });
  els.queueClear.addEventListener("click", () => queue.clear());
  queue.onChange(renderQueue);

  els.btnPlay.addEventListener("click", () => {
    if (!currentId && songs.length > 0) {
      void playSong(songs[0].id);
      return;
    }
    void player.toggle().catch(() => setStatus("Press ▶ again — the browser blocked autoplay.", true));
  });
  els.btnNext.addEventListener("click", () => playNext());
  els.btnPrev.addEventListener("click", playPrev);
  els.volume.addEventListener("input", () => player.setVolume(Number(els.volume.value) / 100));
  els.rate.addEventListener("change", () => player.setRate(Number(els.rate.value)));
  els.progress.addEventListener("pointerdown", () => (scrubbing = true));
  els.progress.addEventListener("pointerup", () => (scrubbing = false));
  els.progress.addEventListener("input", () => {
    if (player.duration > 0) {
      player.seek((Number(els.progress.value) / 1000) * player.duration);
      syncLyrics(true);
    }
  });

  els.lyricOffset.addEventListener("input", () => {
    lyricOffset = Number(els.lyricOffset.value);
    els.lyricOffsetValue.textContent = `${lyricOffset >= 0 ? "+" : ""}${lyricOffset.toFixed(1)}s`;
    syncLyrics(true);
  });
  els.lyricSize.addEventListener("input", () => {
    document.documentElement.style.setProperty("--lyric-size", `${els.lyricSize.value}px`);
  });
  els.lyricsList.addEventListener("click", (e) => {
    const li = (e.target as HTMLElement).closest<HTMLElement>("li[data-index]");
    if (!li) return;
    const line = lyricLines[Number(li.dataset.index)];
    if (line) {
      player.seek(Math.max(0, line.time - lyricOffset));
      syncLyrics(true);
    }
  });

  els.search.addEventListener("input", renderLibrary);
  els.uploadInput.addEventListener("change", () => {
    if (els.uploadInput.files?.length) void handleFiles(els.uploadInput.files);
    els.uploadInput.value = "";
  });
  els.lrcInput.addEventListener("change", () => {
    const file = els.lrcInput.files?.[0];
    if (file) void file.text().then(attachLyricsText);
    els.lrcInput.value = "";
  });

  const openPicker = (): void => els.uploadInput.click();
  els.dropzone.addEventListener("click", openPicker);
  els.dropzone.addEventListener("keydown", (e) => {
    if (e.key === "Enter" || e.key === " ") {
      e.preventDefault();
      openPicker();
    }
  });
  for (const name of ["dragover", "dragenter"] as const) {
    els.dropzone.addEventListener(name, (e) => {
      e.preventDefault();
      els.dropzone.classList.add("dropzone--over");
    });
  }
  els.dropzone.addEventListener("dragleave", () => els.dropzone.classList.remove("dropzone--over"));
  els.dropzone.addEventListener("drop", (e) => {
    e.preventDefault();
    els.dropzone.classList.remove("dropzone--over");
    if (e.dataTransfer?.files.length) void handleFiles(e.dataTransfer.files);
  });

  els.stageToggle.addEventListener("click", toggleStageMode);
  document.addEventListener("keydown", (e) => {
    const target = e.target as HTMLElement;
    const typing = target.matches("input, select, textarea") && target !== els.progress;
    if (e.key === "Escape" && document.body.classList.contains("stage-mode")) toggleStageMode();
    if (typing) return;
    if (e.key === " " && !target.matches("button")) {
      e.preventDefault();
      els.btnPlay.click();
    } else if (e.key === "ArrowRight") player.seekBy(5);
    else if (e.key === "ArrowLeft") player.seekBy(-5);
    else if (e.key.toLowerCase() === "n") playNext();
    else if (e.key.toLowerCase() === "p") playPrev();
    else if (e.key.toLowerCase() === "s") toggleStageMode();
  });

  player.on("play", syncTransportUi);
  player.on("pause", syncTransportUi);
  player.on("loadedmetadata", () => {
    const song = currentSong();
    if (song && player.duration > 0) {
      song.duration = player.duration;
      buildLyrics(song); // plain-text lyrics need the real duration to spread over
      renderLibrary();
    }
    syncTransportUi();
  });
  player.on("timeupdate", () => {
    syncTransportUi();
    syncLyrics();
  });
  player.on("ended", () => playNext(true));
  player.on("error", () => {
    // Ignore the empty-src error before any song is chosen.
    if (currentId) setStatus(`Playback error: ${player.errorMessage || "this file format may not be supported."}`, true);
  });
}

/* ---------------- Init ---------------- */

async function init(): Promise<void> {
  wireEvents();
  document.documentElement.style.setProperty("--lyric-size", `${els.lyricSize.value}px`);
  try {
    const stored = await getAllStoredSongs();
    for (const s of stored) {
      songs.push({
        id: s.id,
        title: s.title,
        artist: s.artist,
        source: "upload",
        lyricsText: s.lyricsText,
        hue: s.hue,
      });
    }
  } catch {
    toast("Saved uploads could not be loaded (browser storage unavailable). Demo songs still work.");
  }
  renderLibrary();
  renderQueue();
  syncTransportUi();
}

void init();



