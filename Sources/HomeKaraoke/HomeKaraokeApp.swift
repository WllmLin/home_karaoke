import SwiftUI

@main
struct HomeKaraokeApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup("HomeKaraoke — Sing at Home") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 1100, minHeight: 700)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("Stage Mode") { store.isStageMode.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
    }
}

/// Generated cover gradient for a song hue (0-360).
func coverGradient(hue: Double) -> LinearGradient {
    LinearGradient(
        colors: [
            Color(hue: hue / 360, saturation: 0.75, brightness: 0.85),
            Color(hue: ((hue + 60).truncatingRemainder(dividingBy: 360)) / 360,
                  saturation: 0.75, brightness: 0.7),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
