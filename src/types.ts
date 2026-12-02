/** Shared domain types for HomeKaraoke. */

export type SongSource = "demo" | "upload";

export interface Song {
  id: string;
  title: string;
  artist: string;
  source: SongSource;
  /** Seconds, when known (demo songs know upfront; uploads after metadata loads). */
  duration?: number;
  /** Raw .lrc (or plain text) lyrics, when available. */
  lyricsText?: string;
  /** Hue 0-360 used to render the generated cover gradient. */
  hue: number;
  /** Demo songs synthesize their audio on demand; uploads resolve from IndexedDB. */
  demoKey?: string;
}

export interface LyricLine {
  /** Start time in seconds. */
  time: number;
  text: string;
}

export interface ParsedLyrics {
  meta: Record<string, string>;
  lines: LyricLine[];
  /** True when lines carry real timestamps (LRC), false for spread plain text. */
  timed: boolean;
}

/** A song record as persisted in IndexedDB (uploads only). */
export interface StoredSong {
  id: string;
  title: string;
  artist: string;
  audio: Blob;
  lyricsText?: string;
  hue: number;
  createdAt: number;
}
