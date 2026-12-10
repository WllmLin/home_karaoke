import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: LibraryStore
    @State private var searchText = ""
    @State private var isImporterPresented = false
    /// True when the picker was opened from "Add folder" (folders only).
    @State private var importFoldersOnly = false
    @State private var isDropTargeted = false
    @State private var keyMonitor: Any?

    private static let importTypes: [UTType] = {
        var types: [UTType] = [.audio, .movie, .mp3, .wav, .plainText, .folder]
        if let lrc = UTType(filenameExtension: "lrc") { types.append(lrc) }
        return types
    }()

    var body: some View {
        Group {
            if store.isStageMode {
                StageView(player: store.player, mic: store.mic)
            } else {
                mainLayout
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toastMessage {
                Text(toast)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.85)))
                    .foregroundStyle(.white)
                    .padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: importFoldersOnly ? [.folder] : Self.importTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                Task { await store.importFiles(urls) }
            }
        }
        .onChange(of: store.isStageMode) { _, on in setFullscreen(on) }
        .onAppear { installKeyMonitor() }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private var mainLayout: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                LibraryView(searchText: searchText)
                    .frame(width: 300)
                Divider()
                PlayerPaneView(player: store.player, mic: store.mic)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                SidePanelView(isImporterPresented: $isImporterPresented, isDropTargeted: $isDropTargeted)
                    .frame(width: 300)
            }
            Divider()
            Text("Player, synced lyrics, queue, library folders, online lyrics lookup, and live mic mixing (gain, echo, reverb). Recording and pitch scoring are next (see README).")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8).padding(.horizontal, 12)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var topBar: some View {
        HStack(spacing: 16) {
            HStack(spacing: 10) {
                Text("🎤").font(.title2)
                VStack(alignment: .leading, spacing: 0) {
                    Text("HomeKaraoke").font(.headline)
                    Text("Your living-room stage").font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("Search title or artist…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 340)
            Spacer()
            Button("＋ Add songs") {
                importFoldersOnly = false
                isImporterPresented = true
            }
            .buttonStyle(.borderedProminent)
            .help("Copy song files (or pick folders to link) into your library")
            Button("📁 Add folder") {
                importFoldersOnly = true
                isImporterPresented = true
            }
            .help("Link a whole music / karaoke folder — subfolders included, files stay where they are")
            Button(store.isStageMode ? "📺 Exit stage" : "📺 Stage mode") {
                store.isStageMode.toggle()
            }
        }
        .padding(12)
    }

    // MARK: - Drag & drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else { return false }

        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in fileProviders {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                }
                if let url {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            let collected = urls
            Task { @MainActor in await store.importFiles(collected) }
        }
        return true
    }

    // MARK: - Keyboard shortcuts & fullscreen

    /// Space play/pause, ←/→ seek 5s, N next, P prev, S stage, M mic mute/on, Esc exit stage.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated {
                handleKey(event) ? nil : event
            }
        }
    }

    /// Returns true when the key was handled (event should be swallowed).
    private func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, store.isStageMode { // Esc
            store.isStageMode = false
            return true
        }
        // Leave typing in text fields alone.
        if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
            return false
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else { return false }

        switch event.keyCode {
        case 49: // Space — let a focused button keep its default Space behaviour
            if NSApp.keyWindow?.firstResponder is NSButton { return false }
            store.togglePlay()
            return true
        case 124: // →
            store.player.seekBy(5)
            return true
        case 123: // ←
            store.player.seekBy(-5)
            return true
        default:
            break
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "n":
            store.playNext()
            return true
        case "p":
            store.playPrev()
            return true
        case "s":
            store.isStageMode.toggle()
            return true
        case "m":
            if store.mic.isEnabled {
                store.mic.toggleMute()
            } else {
                store.mic.setEnabled(true)
            }
            return true
        default:
            return false
        }
    }

    private func setFullscreen(_ on: Bool) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first else { return }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if on != isFullScreen { window.toggleFullScreen(nil) }
    }
}

/// Left pane: searchable song library.
struct LibraryView: View {
    @EnvironmentObject var store: LibraryStore
    var searchText: String

    private var visibleSongs: [Song] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return store.songs }
        return store.songs.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Song library").font(.headline)
                Spacer()
                Text("\(visibleSongs.count) of \(store.songs.count) songs")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.top, 12)

            HStack(spacing: 6) {
                if let activity = store.libraryActivity {
                    ProgressView().controlSize(.small)
                    Text(activity).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("🔎 Find missing lyrics") {
                    Task { await store.findMissingLyricsOnline() }
                }
                .controlSize(.small)
                .disabled(store.libraryActivity != nil)
                .help("Look up synced lyrics on LRCLIB (lrclib.net) for your songs without them")
            }
            .padding(.horizontal, 12)

            if visibleSongs.isEmpty {
                Text("No songs match your search. Try another title, or add songs above.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
            List(visibleSongs) { song in
                SongRowView(song: song)
            }
            .listStyle(.sidebar)
        }
    }
}

struct SongRowView: View {
    @EnvironmentObject var store: LibraryStore
    var song: Song

    var body: some View {
        let isActive = song.id == store.currentID
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(coverGradient(hue: song.hue))
                Text("♪").foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .fontWeight(isActive ? .bold : .regular)
                    .lineLimit(1)
                Text(metaText)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button("▶") { store.playSong(song.id) }
                .help("Play \(song.title)")
            Button("+ Queue") { store.enqueue(song.id) }
                .help("Add \(song.title) to queue")
            if song.source == .upload {
                Button(role: .destructive) { store.deleteSong(song.id) } label: {
                    Image(systemName: "trash")
                }
                .help(song.isLinked ? "Remove \(song.title) from the library (the file stays on disk)"
                                    : "Delete \(song.title)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.playSong(song.id) }
        .contextMenu {
            Button("Play") { store.playSong(song.id) }
            Button("Add to queue") { store.enqueue(song.id) }
            Button("Find lyrics online") { Task { await store.findLyricsOnline(song.id) } }
            if song.source == .upload {
                Divider()
                Button(song.isLinked ? "Remove from library (keeps file)" : "Delete", role: .destructive) {
                    store.deleteSong(song.id)
                }
            }
        }
        .listRowBackground(isActive ? Color.accentColor.opacity(0.15) : Color.clear)
    }

    private var metaText: String {
        var parts = [song.source == .demo ? "Demo" : (song.isLinked ? "Folder" : "Upload"), song.artist]
        if let duration = song.duration { parts.append(formatTime(duration)) }
        if song.lyricsText != nil { parts.append("♫ lyrics") }
        return parts.joined(separator: " · ")
    }
}

/// Right pane: Up Next queue + add-your-music drop zone.
struct SidePanelView: View {
    @EnvironmentObject var store: LibraryStore
    @Binding var isImporterPresented: Bool
    @Binding var isDropTargeted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            queueSection
            Divider()
            foldersSection
            Divider()
            uploadSection
            Spacer()
        }
        .padding(12)
    }

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Library folders").font(.headline)
                Spacer()
                Button("↻ Rescan") { Task { await store.rescanFolders() } }
                    .disabled(store.libraryFolders.isEmpty || store.libraryActivity != nil)
                    .help("Pick up new songs and .lrc files added to these folders")
            }
            if store.libraryFolders.isEmpty {
                Text("Link a music or karaoke folder with “📁 Add folder” (or drop a folder here). Subfolders are included and files are played in place — nothing is copied.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(store.libraryFolders, id: \.self) { path in
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                        VStack(alignment: .leading, spacing: 1) {
                            Text((path as NSString).lastPathComponent).lineLimit(1)
                            Text((path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button { store.removeLibraryFolder(path) } label: { Image(systemName: "xmark") }
                            .help("Unlink this folder and its songs (files stay on disk)")
                    }
                }
            }
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Up next").font(.headline)
                Spacer()
                Button("Clear") { store.queueClear() }
            }
            if store.queue.isEmpty {
                Text("Queue is empty. Use “+ Queue” on any song and it will auto-play next.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(store.queue.items.enumerated()), id: \.offset) { index, id in
                    let song = store.songs.first { $0.id == id }
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(song?.title ?? "Unknown song").lineLimit(1)
                            Text(song?.artist ?? "")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button { store.queueMoveUp(index) } label: { Image(systemName: "chevron.up") }
                            .help("Move up")
                        Button { store.queueMoveDown(index) } label: { Image(systemName: "chevron.down") }
                            .help("Move down")
                        Button { store.queueRemove(index) } label: { Image(systemName: "xmark") }
                            .help("Remove from queue")
                    }
                }
            }
        }
    }

    private var uploadSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Add your music").font(.headline)
            VStack(spacing: 6) {
                Text("Drag & drop MP3 / WAV / MP4 files or folders here").fontWeight(.semibold)
                Text("Drop a matching .lrc with the same name\n(e.g. my-song.mp3 + my-song.lrc) for synced lyrics.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .foregroundStyle(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
            )
            .contentShape(Rectangle())
            .onTapGesture { isImporterPresented = true }

            VStack(alignment: .leading, spacing: 4) {
                Text("• Uploads are saved in ~/Library/Application Support/HomeKaraoke — they survive a relaunch.")
                Text("• No .lrc? Use “Find lyrics online” (right-click a song) to fetch synced lyrics from LRCLIB, or drop a plain .txt and lines will be spread across the song.")
                Text("• Shortcuts: Space play/pause · ←/→ seek 5s · N next · P prev · S stage mode · M mic mute/on · Esc exit stage")
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}
