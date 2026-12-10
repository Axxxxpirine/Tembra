import Foundation
import Observation

@MainActor @Observable final class DiarizationController {
    private(set) var activeSessionID: UUID?
    private(set) var progress: Double = 0
    private var task: Task<Void, Never>?
    private var interruption = false
    @ObservationIgnored private var lastPublishedPercent = -1
    @ObservationIgnored private var lastSave = ContinuousClock.now
    private let engine: any SpeakerDiarizing

    /// Progress is shown live from memory; the record itself is rewritten at most this often.
    private static let saveInterval: Duration = .seconds(5)

    init(engine: any SpeakerDiarizing = FluidAudioDiarizationEngine()) {
        self.engine = engine
    }

    func start(_ id: UUID, capture: CaptureController) {
        guard task == nil, capture.current == nil, let store = capture.store else { return }
        do {
            var started: DiarizationJob?
            let session = try capture.update(id) { started = try $0.beginDiarization(deviceID: AppEnvironment.deviceID) }
            guard let job = started else { throw SpeakerDiarizationError.staleJob }
            activeSessionID = id
            progress = 0
            lastPublishedPercent = -1
            lastSave = .now
            interruption = false
            let url = store.audioURL(session)
            task = Task {
                defer {
                    activeSessionID = nil
                    progress = 0
                    task = nil
                }
                do {
                    let hash = try await Task.detached(priority: .utility) { try SessionStore.digest(url) }.value
                    try Task.checkCancellation()
                    guard hash == job.sourceAudioSHA256 else { throw SpeakerDiarizationError.staleJob }
                    let turns = try await engine.diarize(url: url) { event in
                        try Task.checkCancellation()
                        try await self.receive(event, id: id, jobID: job.id, capture: capture)
                    }
                    try Task.checkCancellation()
                    let aligning = try capture.update(id, local: false) { try $0.updateDiarization(jobID: job.id, stage: .aligning, progress: 1) }
                    guard let source = aligning.diarizationSource(jobID: job.id) else { throw SpeakerDiarizationError.staleJob }
                    // Matching every word of a long session with the turns is computed off the
                    // main thread; the result is then installed into the session as it is now.
                    let duration = aligning.duration
                    let prepared = try await Task.detached(priority: .userInitiated) {
                        try SpeakerAttribution.prepare(source, turns: turns, duration: duration)
                    }.value
                    try Task.checkCancellation()
                    try capture.update(id) { _ = try $0.completeDiarization(jobID: job.id, prepared: prepared) }
                } catch {
                    do {
                        let stage: DiarizationStage = Task.isCancelled ? (interruption ? .interrupted : .cancelled) : .failed
                        let message = Task.isCancelled
                            ? String(localized: "L’audio et la transcription sont conservés. Vous pouvez relancer la détection.")
                            : error.localizedDescription
                        try capture.update(id) { try $0.updateDiarization(jobID: job.id, stage: stage, message: message) }
                    } catch { capture.errorMessage = error.localizedDescription }
                }
            }
        } catch { capture.errorMessage = error.localizedDescription }
    }

    private func receive(
        _ event: SpeakerDiarizationEvent,
        id: UUID,
        jobID: UUID,
        capture: CaptureController
    ) throws {
        guard activeSessionID == id else { throw SpeakerDiarizationError.staleJob }
        switch event {
        case .stage(let stage):
            try capture.update(id, local: false) { try $0.updateDiarization(jobID: jobID, stage: stage, progress: stage == .processing ? 0 : nil) }
            lastSave = .now
        case .progress(let value):
            progress = value
            // Decided before touching the session: most progress ticks change nothing worth keeping.
            let percent = Int(value * 100)
            guard percent >= lastPublishedPercent + 2 || percent == 100 else { return }
            lastPublishedPercent = percent
            let due = ContinuousClock.now - lastSave >= Self.saveInterval
            try capture.update(id, local: false, persist: due) { try $0.updateDiarization(jobID: jobID, progress: value) }
            if due { lastSave = .now }
        }
    }

    func cancel(background: Bool = false) {
        interruption = background
        task?.cancel()
    }

    func waitUntilFinished() async { await task?.value }
}
