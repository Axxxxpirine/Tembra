import AVFoundation
import Observation

/// Tells a recording played to its end apart from playback stopped by something else.
private final class PlaybackEnd: NSObject, AVAudioPlayerDelegate {
    let onEnd: @MainActor @Sendable () -> Void
    init(onEnd: @escaping @MainActor @Sendable () -> Void) { self.onEnd = onEnd }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let onEnd = onEnd
        Task { @MainActor in onEnd() }
    }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let onEnd = onEnd
        Task { @MainActor in onEnd() }
    }
}

@MainActor @Observable final class AudioPlayer {
    private(set) var playing = false
    private(set) var preparing = false
    @ObservationIgnored private var audioOwner: UUID?
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    var error: String?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playbackEnd: PlaybackEnd?
    @ObservationIgnored private var timer: Timer?
    func toggle(url: URL) async {
        if playing || preparing { stop(); return }
        guard CaptureController.shared.current == nil, !CaptureController.shared.busy else { return }
        let token = UUID(); audioOwner = token; preparing = true; error = nil
        defer { if audioOwner == token { preparing = false } }
        do {
            try await AudioSessionCoordinator.shared.activate(for: token, purpose: .playback)
            guard audioOwner == token, CaptureController.shared.current == nil, !CaptureController.shared.busy else {
                await AudioSessionCoordinator.shared.deactivate(for: token)
                if audioOwner == token { audioOwner = nil; preparing = false }
                return
            }
            let next = try AVAudioPlayer(contentsOf: url)
            let end = PlaybackEnd { [weak self, weak next] in
                // Only the player still in use may rewind: a late callback changes nothing.
                guard let self, let next, self.player === next else { return }
                self.stop(); self.position = 0
            }
            next.delegate = end
            next.currentTime = min(position, max(0, next.duration - 0.01))
            guard next.play() else { throw CaptureError.start }
            player = next; playbackEnd = end; duration = next.duration; playing = true
            let ticker = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let player = self.player else { return }
                    if player.isPlaying { self.position = player.currentTime }
                    // Paused by the system (a call, headphones unplugged): keep the position so
                    // listening resumes where it stopped. The end of the file is reported by the
                    // player itself and is the only case that rewinds.
                    else { self.position = player.currentTime; self.stop() }
                }
            }
            RunLoop.main.add(ticker, forMode: .common)
            timer = ticker
        } catch {
            if audioOwner == token { self.error = String(localized: "Lecture impossible : \(error.localizedDescription)"); preparing = false; audioOwner = nil }
            await AudioSessionCoordinator.shared.deactivate(for: token)
        }
    }
    func seek(_ time: Double) { position = time; player?.currentTime = time }
    func stop() {
        // Released, not just paused: an idle player keeps its buffers and the audio file open.
        // `position` is kept, so the next « Écouter » resumes from there.
        player?.stop(); player?.delegate = nil; player = nil; playbackEnd = nil
        playing = false; timer?.invalidate(); timer = nil
        preparing = false
        if let token = audioOwner {
            audioOwner = nil
            Task { await AudioSessionCoordinator.shared.deactivate(for: token) }
        }
    }
}
