import Foundation
import Observation

/// The brief's single « Analyser » action on the Mac: transcription, distinction of voices,
/// then the ChatGPT report. Each step reuses the existing local controllers and keeps their
/// saved state, so an interruption never loses what was already produced.
@MainActor @Observable final class AnalysisPipeline {
    private(set) var activeSessionID: UUID?
    private(set) var step: String?
    private(set) var outcomes: [UUID: Outcome] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    let chatGPT: ChatGPTService

    struct Outcome: Equatable {
        var message: String
        var failed: Bool
    }

    init(chatGPT: ChatGPTService) {
        self.chatGPT = chatGPT
    }

    func run(
        _ id: UUID,
        distinguishVoices: Bool,
        capture: CaptureController,
        transcription: TranscriptionController,
        diarization: DiarizationController
    ) {
        guard task == nil, capture.current == nil, !capture.busy, transcription.activeSessionID == nil, diarization.activeSessionID == nil else { return }
        activeSessionID = id
        outcomes[id] = nil
        // Reserved for the whole sequence, gaps between two steps included: the session cannot
        // be deleted, and no other local job can slip in and make the next step give up.
        capture.reserve(id)
        task = Task {
            defer { capture.release(id); activeSessionID = nil; step = nil; task = nil }
            do {
                var session = try capture.session(id)

                if session.currentTranscript == nil {
                    step = String(localized: "Transcription sur ce Mac")
                    transcription.start(id, capture: capture)
                    guard transcription.activeSessionID == id else { throw PipelineError.step(Self.unavailable) }
                    await transcription.waitUntilFinished()
                    try Task.checkCancellation()
                    session = try capture.session(id)
                    guard session.currentTranscript != nil else {
                        throw PipelineError.step(session.latestTranscriptionJob?.message ?? String(localized: "La transcription n’a pas abouti."))
                    }
                }

                var voicesNote: String?
                let attributed = session.currentTranscript?.segments.contains { $0.speakerID != nil } == true
                if distinguishVoices, !attributed {
                    step = String(localized: "Distinction des voix sur ce Mac")
                    diarization.start(id, capture: capture)
                    await diarization.waitUntilFinished()
                    try Task.checkCancellation()
                    session = try capture.session(id)
                    if session.latestDiarizationJob?.stage != .completed {
                        let reason = session.latestDiarizationJob?.message ?? String(localized: "détection non terminée")
                        voicesNote = String(localized: "Voix non distinguées : \(reason).")
                    }
                }

                step = String(localized: "Préparation de la transcription")
                let request = try AnalysisRequest(session: session)
                step = String(localized: "Envoi à ChatGPT")
                let answer = try await chatGPT.analyze(request)
                step = String(localized: "Vérification des références")
                let provider = "ChatGPT · \(chatGPT.selectedModel?.name ?? String(localized: "modèle inconnu"))"
                var discarded = 0
                // Checked against the session as it is now: a passage corrected meanwhile keeps
                // its reference, one that no longer exists drops the element that cited it.
                try capture.update(id) { latest in
                    let (analysis, dropped) = try request.analysis(from: answer, against: latest, provider: provider)
                    latest.analyses.append(analysis)
                    discarded = dropped
                }

                var message = String(localized: "Compte rendu créé. Relisez-le avant de le partager.")
                if discarded > 0 {
                    message += " " + String(localized: "\(discarded) éléments sans passage source vérifiable ont été écartés.")
                }
                if let voicesNote { message += " " + voicesNote }
                outcomes[id] = Outcome(message: message, failed: false)
            } catch is CancellationError {
                outcomes[id] = Outcome(message: ChatGPTError.cancelled.localizedDescription, failed: true)
            } catch ChatGPTError.cancelled {
                outcomes[id] = Outcome(message: ChatGPTError.cancelled.localizedDescription, failed: true)
            } catch {
                outcomes[id] = Outcome(message: error.localizedDescription, failed: true)
            }
        }
    }

    func cancel(transcription: TranscriptionController, diarization: DiarizationController) {
        guard let id = activeSessionID else { return }
        if transcription.activeSessionID == id { transcription.cancel() }
        if diarization.activeSessionID == id { diarization.cancel() }
        chatGPT.cancelAnalysis()
        task?.cancel()
    }

    private static var unavailable: String { String(localized: "La transcription n’a pas abouti.") }

    private enum PipelineError: LocalizedError {
        case step(String)
        var errorDescription: String? { switch self { case .step(let message): message } }
    }
}
