import Foundation
import Observation

@MainActor @Observable final class TranscriptionController {
    var activeSessionID: UUID?
    var availability: SpeechAvailability?
    private var task: Task<Void, Never>?
    private var interruption = false
    @ObservationIgnored private var lastSave = ContinuousClock.now
    private let engine: any LocalSpeechEngine = AppleSpeechEngine()

    /// Recognized passages are published as they arrive but written to disk at most this often:
    /// encoding the record of a long session for every passage would stall the interface.
    private static let saveInterval: Duration = .seconds(5)

    /// Language of the next transcription on this device, remembered between sessions.
    var language: SpeechLanguage = .preferred {
        didSet { SpeechLanguage.preferred = language }
    }

    func refreshAvailability() async {
        let language = language
        availability = nil
        let result = await engine.availability(for: language)
        if language == self.language { availability = result }
    }

    func start(_ id: UUID, capture: CaptureController) {
        guard task == nil, capture.current == nil, let store = capture.store else { return }
        let language = language
        activeSessionID = id; interruption = false
        task = Task {
            defer { activeSessionID = nil; task = nil }
            let job: TranscriptionJob, url: URL
            do {
                guard let locale = await engine.locale(for: language) else { throw LocalSpeechError.unavailable }
                var started: TranscriptionJob?
                let session = try capture.update(id) {
                    started = try $0.beginTranscription(deviceID: AppEnvironment.deviceID, language: locale.identifier(.bcp47))
                }
                guard let started else { throw TranscriptError.staleJob }
                job = started
                url = store.audioURL(session)
                lastSave = .now
            } catch { capture.errorMessage = error.localizedDescription; return }
            do {
                let hash = try await Task.detached(priority: .utility) { try SessionStore.digest(url) }.value
                try Task.checkCancellation()
                guard hash == job.sourceAudioSHA256 else { throw LocalSpeechError.changedAudio }
                try await engine.transcribe(url: url, locale: Locale(identifier: job.language ?? "fr-FR")) { event in
                    try Task.checkCancellation()
                    try await self.receive(event, id: id, jobID: job.id, capture: capture)
                }
                try Task.checkCancellation()
                try capture.update(id) { _ = try $0.completeTranscription(jobID: job.id) }
            } catch {
                do {
                    let stage: TranscriptionStage = Task.isCancelled ? (interruption ? .interrupted : .cancelled) : .failed
                    let message = Task.isCancelled ? String(localized: "Les passages déjà obtenus sont conservés. Gardez Tembra ouvert pendant une nouvelle transcription.") : error.localizedDescription
                    // Also writes the passages received since the last periodic save.
                    try capture.update(id) { try $0.updateTranscription(jobID: job.id, stage: stage, message: message) }
                } catch { capture.errorMessage = error.localizedDescription }
            }
        }
    }

    private func receive(_ event: LocalSpeechEvent, id: UUID, jobID: UUID, capture: CaptureController) throws {
        guard activeSessionID == id else { throw TranscriptError.staleJob }
        switch event {
        case .stage(let stage):
            try capture.update(id, local: false) { try $0.updateTranscription(jobID: jobID, stage: stage) }
            lastSave = .now
        case .segment(let segment):
            try capture.update(id, local: false, persist: false) { try $0.updateTranscription(jobID: jobID, segment: segment) }
            guard ContinuousClock.now - lastSave >= Self.saveInterval else { return }
            try capture.persist(id)
            lastSave = .now
        }
    }
    func cancel(background: Bool = false) { interruption = background; task?.cancel() }
    /// Returns once the running transcription, if any, has finished or stopped.
    func waitUntilFinished() async { await task?.value }
}
