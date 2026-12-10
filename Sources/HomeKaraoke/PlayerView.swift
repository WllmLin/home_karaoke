import SwiftUI
import UniformTypeIdentifiers

/// Centre pane: now-playing header, transport, lyric tools, synced lyrics.
struct PlayerPaneView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject var player: PlayerEngine
    @ObservedObject var mic: MicMixerEngine
    @State private var isLyricsImporterPresented = false

    private static let lyricTypes: [UTType] = {
        var types: [UTType] = [.plainText]
        if let lrc = UTType(filenameExtension: "lrc") { types.append(lrc) }
        return types
    }()

    var body: some View {
        Group {
            if let song = store.currentSong {
                nowPlaying(song)
            } else {
                VStack(spacing: 12) {
                    Text("🎵").font(.system(size: 48))
                    Text("Pick a song to start singing").font(.title2).fontWeight(.semibold)
                    Text("Choose a demo song from the library, or add your own MP3 with “＋ Add songs”.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    MicMixerView(mic: mic)
                        .frame(maxWidth: 640)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            }
        }
        .fileImporter(
            isPresented: $isLyricsImporterPresented,
            allowedContentTypes: Self.lyricTypes,
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                store.attachLyricsFile(url)
            }
        }
    }

    @ViewBuilder
    private func nowPlaying(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(coverGradient(hue: song.hue))
                    Text("♪").font(.title).foregroundStyle(.white)
                }
                .frame(width: 64, height: 64)

                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).font(.title3).fontWeight(.bold).lineLimit(1)
                    Text(song.artist).foregroundStyle(.secondary).lineLimit(1)
                    Text(store.statusMessage)
                        .font(.caption)
                        .foregroundStyle(store.statusIsError ? Color.red : Color.secondary)
                }
                Spacer()
            }

            ProgressSlider(player: player)

            TransportView(player: player)

            MicMixerView(mic: mic)

            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lyric timing \(store.lyricOffset >= 0 ? "+" : "")\(String(format: "%.1f", store.lyricOffset))s")
                        .font(.caption).foregroundStyle(.secondary)
                    Slider(value: $store.lyricOffset, in: -5...5, step: 0.1)
                        .frame(width: 170)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lyric size").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $store.lyricSize, in: 16...40, step: 1)
                        .frame(width: 140)
                }
                Button("Attach .lrc lyrics") { isLyricsImporterPresented = true }
                Button("🔎 Find lyrics online") {
                    Task { await store.findLyricsOnline(song.id) }
                }
                .help("Search LRCLIB (lrclib.net) for synced lyrics by title and artist")
                Spacer()
            }

            LyricsListView(player: player)

            StageFocusView(player: player)
        }
        .padding()
    }
}

/// Seek bar with current / duration labels.
struct ProgressSlider: View {
    @ObservedObject var player: PlayerEngine
    @State private var scrubTime: Double?

    var body: some View {
        HStack(spacing: 8) {
            Text(formatTime(scrubTime ?? player.currentTime))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { scrubTime ?? player.currentTime },
                    set: { scrubTime = $0 }
                ),
                in: 0...max(player.duration, 0.01),
                onEditingChanged: { editing in
                    if !editing, let target = scrubTime {
                        player.seek(to: target)
                        scrubTime = nil
                    }
                }
            )
            Text(formatTime(player.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Prev / play-pause / next + volume + playback speed.
struct TransportView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject var player: PlayerEngine

    var body: some View {
        HStack(spacing: 14) {
            Button { store.playPrev() } label: { Image(systemName: "backward.fill") }
                .help("Previous song (P)")
            Button { store.togglePlay() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
            }
            .buttonStyle(.plain)
            .help("Play or pause (Space)")
            Button { store.playNext() } label: { Image(systemName: "forward.fill") }
                .help("Next song (N)")

            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary)
                Slider(value: $player.volume, in: 0...1).frame(width: 110)
            }

            Picker("Speed", selection: $player.rate) {
                Text("0.75×").tag(0.75)
                Text("0.9×").tag(0.9)
                Text("1×").tag(1.0)
                Text("1.1×").tag(1.1)
                Text("1.25×").tag(1.25)
            }
            .frame(width: 90)
            Spacer()
        }
    }
}

/// The active lyric line index for the player's current position.
@MainActor
func activeLyricIndex(store: LibraryStore, player: PlayerEngine) -> Int {
    findActiveIndex(store.lyricLines, at: player.currentTime + store.lyricOffset)
}

/// Scrolling synced-lyrics list: active line highlighted, click a line to seek.
struct LyricsListView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject var player: PlayerEngine

    var body: some View {
        let active = activeLyricIndex(store: store, player: player)
        ScrollViewReader { proxy in
            ScrollView {
                if store.lyricLines.isEmpty {
                    Text("No lyrics yet — try “Find lyrics online” or “Attach .lrc lyrics” above, then sing along!")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else {
                    LazyVStack(spacing: 6) {
                        Text("Lyrics will appear here. Click any line to jump to it.")
                            .font(.caption).foregroundStyle(.tertiary)
                            .padding(.bottom, 8)
                        ForEach(Array(store.lyricLines.enumerated()), id: \.offset) { index, line in
                            Text(line.text.isEmpty ? "♪" : line.text)
                                .font(.system(size: store.lyricSize))
                                .fontWeight(index == active ? .bold : .regular)
                                .foregroundStyle(
                                    index == active ? Color.primary
                                        : (index < active ? Color.secondary.opacity(0.5) : Color.secondary)
                                )
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(index == active ? Color.accentColor.opacity(0.18) : Color.clear)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.seek(to: max(0, line.time - store.lyricOffset))
                                }
                                .id(index)
                        }
                    }
                    .padding()
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .onChange(of: active) { _, newValue in
                guard newValue >= 0 else { return }
                withAnimation { proxy.scrollTo(newValue, anchor: .center) }
            }
        }
        .frame(minHeight: 220)
    }
}

/// Big current / next line under the lyrics box (also used on the stage).
struct StageFocusView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject var player: PlayerEngine
    var large: Bool = false

    var body: some View {
        let lines = store.lyricLines
        let active = activeLyricIndex(store: store, player: player)
        let current: String = {
            if lines.isEmpty { return "♪ Sing along ♪" }
            if active >= 0 { return lines[active].text.isEmpty ? "♪" : lines[active].text }
            return "🎤 Get ready…"
        }()
        let next: String = (active + 1 < lines.count && active + 1 >= 0) ? lines[active + 1].text : ""

        VStack(spacing: large ? 18 : 6) {
            Text(current)
                .font(.system(size: large ? max(store.lyricSize * 2.4, 44) : 26, weight: .bold))
                .multilineTextAlignment(.center)
            if !next.isEmpty {
                Text(next)
                    .font(.system(size: large ? 32 : 18))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, large ? 0 : 8)
    }
}

/// Stage (TV) mode: big current/next lyric lines, minimal transport.
struct StageView: View {
    @EnvironmentObject var store: LibraryStore
    @ObservedObject var player: PlayerEngine
    @ObservedObject var mic: MicMixerEngine

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            VStack(spacing: 28) {
                if let song = store.currentSong {
                    VStack(spacing: 4) {
                        Text(song.title).font(.title2).fontWeight(.semibold).foregroundStyle(.white)
                        Text(song.artist).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer()
                StageFocusView(player: player, large: true)
                    .foregroundStyle(.white)
                Spacer()
                ProgressSlider(player: player)
                    .frame(maxWidth: 720)
                HStack(spacing: 22) {
                    Button { store.playPrev() } label: { Image(systemName: "backward.fill") }
                    Button { store.togglePlay() } label: {
                        Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 44))
                    }
                    .buttonStyle(.plain)
                    Button { store.playNext() } label: { Image(systemName: "forward.fill") }
                }
                .font(.title2)
                .foregroundStyle(.white)
                MicStageControlView(mic: mic)
            }
            .padding(40)

            Button("Exit stage") { store.isStageMode = false }
                .padding()
                .foregroundStyle(.white)
        }
    }
}
