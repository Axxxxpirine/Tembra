import AVFoundation

/// French test recording made at run time by the system speech synthesizer, so that no recording
/// of a system voice ships with the sources (Apple's licence does not allow sharing one publicly).
/// Shared by the iPhone integration tests and the Mac tests.
final class SyntheticFrenchSpeech: @unchecked Sendable {
    static let sentence = "Bonjour à tous, merci d’être venus à cette réunion de chantier."

    struct Recording {
        let url: URL
        let duration: TimeInterval
    }

    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false

    private init(url: URL) { self.url = url }

    /// Returns nil when no French voice is installed. Delete the file once the test is done.
    static func make() async throws -> Recording? {
        guard let voice = AVSpeechSynthesisVoice(language: "fr-FR") else { return nil }
        let utterance = AVSpeechUtterance(string: sentence)
        utterance.voice = voice
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tembra-francais-\(UUID().uuidString).caf")
        let recorder = SyntheticFrenchSpeech(url: url)
        let synthesizer = AVSpeechSynthesizer()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            recorder.start(continuation)
            synthesizer.write(utterance) { buffer in recorder.receive(buffer) }
        }
        withExtendedLifetime(synthesizer) {}
        let file = try AVAudioFile(forReading: url)
        return Recording(url: url, duration: Double(file.length) / file.fileFormat.sampleRate)
    }

    private func start(_ continuation: CheckedContinuation<Void, Error>) {
        lock.withLock { self.continuation = continuation }
    }

    /// The synthesizer delivers the speech in chunks and ends with an empty buffer.
    private func receive(_ buffer: AVAudioBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let pcm = buffer as? AVAudioPCMBuffer else { return }
        guard pcm.frameLength > 0 else {
            finished = true
            file = nil
            if let failure { continuation?.resume(throwing: failure) } else { continuation?.resume() }
            continuation = nil
            return
        }
        guard failure == nil else { return }
        do {
            if file == nil {
                file = try AVAudioFile(
                    forWriting: url,
                    settings: pcm.format.settings,
                    commonFormat: pcm.format.commonFormat,
                    interleaved: pcm.format.isInterleaved
                )
            }
            try file?.write(from: pcm)
        } catch {
            failure = error
        }
    }
}
