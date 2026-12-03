import AVFoundation
import Foundation

/// PlayerEngine wraps a single AVPlayer behind a small published-state API.
/// Future features (mic mixer, pitch scorer, visualizer) observe this object
/// instead of touching the player directly — this is the main extension seam.
@MainActor
final class PlayerEngine: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0

    @Published var volume: Double = 0.8 {
        didSet { player.volume = Float(min(max(volume, 0), 1)) }
    }
    @Published var rate: Double = 1.0 {
        didSet { if isPlaying { player.rate = Float(rate) } }
    }

    var onEnded: (() -> Void)?
    var onDurationLoaded: ((Double) -> Void)?
    var onError: ((String) -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var currentItemID: ObjectIdentifier?

    init() {
        player.volume = Float(volume)
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            let seconds = CMTimeGetSeconds(time)
            Task { @MainActor in
                guard seconds.isFinite else { return }
                self?.currentTime = seconds
            }
        }
    }

    func load(url: URL) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObservation = nil

        let item = AVPlayerItem(url: url)
        currentItemID = ObjectIdentifier(item)
        player.replaceCurrentItem(with: item)
        currentTime = 0
        duration = 0
        isPlaying = false

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.onEnded?()
            }
        }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? "this file format may not be supported."
            Task { @MainActor in self?.onError?(message) }
        }

        let itemID = currentItemID
        Task { [weak self] in
            if let loaded = try? await item.asset.load(.duration) {
                let seconds = CMTimeGetSeconds(loaded)
                guard let self, self.currentItemID == itemID, seconds.isFinite, seconds > 0 else { return }
                self.duration = seconds
                self.onDurationLoaded?(seconds)
            }
        }
    }

    func play() {
        player.playImmediately(atRate: Float(rate))
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        currentTime = clamped
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        )
    }

    func seekBy(_ delta: Double) {
        seek(to: currentTime + delta)
    }
}
