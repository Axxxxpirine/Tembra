import AVFoundation

private struct AudioActivationFailure: LocalizedError, Sendable {
    let diagnostic: String
    var errorDescription: String? { String(localized: "Activation audio refusée par iOS (\(diagnostic)).") }
}

/// Serializes capture/playback ownership away from the UI executor. A late
/// player teardown cannot deactivate a newer recording's audio session.
actor AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    enum Purpose: Sendable { case recording, playback }
    private var owner: UUID?
    private var operating = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if operating { await withCheckedContinuation { waiters.append($0) } }
        else { operating = true }
    }
    private func release() {
        if waiters.isEmpty { operating = false }
        else { waiters.removeFirst().resume() }
    }
    func activate(for newOwner: UUID, purpose: Purpose) async throws {
        await acquire(); defer { release() }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        switch purpose {
        case .recording: try session.setCategory(.record, mode: .default)
        case .playback: try session.setCategory(.playback, mode: .spokenAudio)
        }
        // The async activation API introduced with iOS 27 can return false when
        // invoked by an AudioRecordingIntent on the lock screen. The stable API
        // carries the system-granted recording intent through correctly.
        do {
            try session.setActive(true)
        } catch {
            let system = error as NSError
            throw AudioActivationFailure(diagnostic: "\(system.domain) · \(system.code) · \(system.localizedDescription)")
        }
        #endif
        // macOS has no shared audio session: ownership alone keeps capture and playback exclusive.
        owner = newOwner
    }
    func deactivate(for expectedOwner: UUID) async {
        await acquire(); defer { release() }
        guard owner == expectedOwner else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        owner = nil
    }
}
