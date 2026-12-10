import Foundation

public enum TranscriptionStage: String, Codable, Sendable {
    case checking, downloading, transcribing, completed, cancelled, interrupted, failed
    public var isActive: Bool { self == .checking || self == .downloading || self == .transcribing }
    public var label: String {
        switch self {
        case .checking: String(localized: "Vérification de la transcription locale")
        case .downloading: String(localized: "Préparation du modèle de reconnaissance vocale")
        case .transcribing:
            #if os(macOS)
            String(localized: "Transcription sur ce Mac")
            #else
            String(localized: "Transcription sur cet iPhone")
            #endif
        case .completed: String(localized: "Transcription terminée")
        case .cancelled: String(localized: "Transcription annulée")
        case .interrupted: String(localized: "Transcription interrompue")
        case .failed: String(localized: "Transcription non terminée")
        }
    }
}
public struct TranscriptionJob: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var startedAt = Date()
    public var stage: TranscriptionStage = .checking
    public var sourceAudioSHA256: String
    public var baseTranscriptID: UUID?
    public var segments: [TranscriptSegment] = []
    public var message: String?
    public var completedAt: Date?
    /// Only the device running a job may mark it interrupted; others just display it.
    public var deviceID: String?
    /// Transcriber locale of this job ("de-CH"); absent for earlier, French-only jobs.
    public var language: String?
}
public enum TranscriptError: LocalizedError {
    case busy, unfinalizedAudio, staleJob, invalidSegment, changedTranscript, missingVersion
    public var errorDescription: String? {
        switch self {
        case .busy: String(localized: "Une transcription est déjà en cours. Attendez sa fin ou annulez-la.")
        case .unfinalizedAudio: String(localized: "L’audio doit être finalisé et vérifié avant de le transcrire.")
        case .staleJob: String(localized: "Ce traitement ne correspond plus à la version actuelle. Aucun texte existant n’a été remplacé.")
        case .invalidSegment: String(localized: "Un passage reçu présente des horodatages invalides. Les passages précédents sont conservés.")
        case .changedTranscript: String(localized: "La version a changé pendant la modification. Rouvrez le passage avant de le corriger.")
        case .missingVersion: String(localized: "Cette version de transcription n’est plus disponible.")
        }
    }
}
extension Session {
    public var latestTranscriptionJob: TranscriptionJob? { transcriptionJobs?.last }
    public mutating func beginTranscription(deviceID: String? = nil, language: String = "fr-FR") throws -> TranscriptionJob {
        guard latestTranscriptionJob?.stage.isActive != true else { throw TranscriptError.busy }
        guard state == .saved || state == .interrupted, duration > 0, let hash = audioSHA256 else { throw TranscriptError.unfinalizedAudio }
        var job = TranscriptionJob(sourceAudioSHA256: hash, baseTranscriptID: currentTranscript?.id)
        job.deviceID = deviceID
        job.language = language
        if transcriptionJobs == nil { transcriptionJobs = [] }
        transcriptionJobs?.append(job)
        return job
    }
    public mutating func updateTranscription(jobID: UUID, stage: TranscriptionStage? = nil, segment: TranscriptSegment? = nil, message: String? = nil) throws {
        guard var job = latestTranscriptionJob, job.id == jobID, job.stage.isActive,
              job.sourceAudioSHA256 == audioSHA256 else { throw TranscriptError.staleJob }
        if let segment {
            guard segment.start.isFinite, segment.end.isFinite, segment.start >= 0,
                  segment.end >= segment.start, segment.end <= duration + 0.5,
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !job.segments.contains(where: { $0.id == segment.id }),
                  segment.start >= (job.segments.last?.start ?? 0) else { throw TranscriptError.invalidSegment }
            // Word times only refine the attribution of voices: one word slightly outside its
            // passage is brought back inside rather than failing an hour of transcription.
            job.segments.append(segment.withSanitizedWords())
        }
        if let stage { job.stage = stage; if !stage.isActive { job.completedAt = Date() } }
        job.message = message
        if let index = transcriptionJobs?.indices.last { transcriptionJobs?[index] = job }
    }
    public mutating func completeTranscription(jobID: UUID) throws -> Transcript {
        guard let job = latestTranscriptionJob, job.id == jobID, job.stage.isActive,
              job.sourceAudioSHA256 == audioSHA256 else { throw TranscriptError.staleJob }
        let previous = currentTranscript?.id
        var transcript = Transcript(segments: job.segments)
        transcript.sourceAudioSHA256 = job.sourceAudioSHA256
        transcript.language = job.language ?? "fr-FR"
        transcript.origin = TranscriptOrigin.apple(locale: transcript.language ?? "fr-FR")
        transcripts.append(transcript)
        // A generated candidate never displaces a previously selected/corrected version.
        selectedTranscriptID = previous ?? transcript.id
        if previous == nil { markEdited("selection") }
        try updateTranscription(jobID: jobID, stage: .completed)
        return transcript
    }
    public mutating func selectTranscript(_ id: UUID) throws {
        guard transcripts.contains(where: { $0.id == id }) else { throw TranscriptError.missingVersion }
        selectedTranscriptID = id
        markEdited("selection")
    }
    public mutating func correctSegment(transcriptID: UUID, segmentID: UUID, text: String) throws {
        guard var version = currentTranscript, version.id == transcriptID else { throw TranscriptError.changedTranscript }
        guard let index = version.segments.firstIndex(where: { $0.id == segmentID }) else { throw TranscriptError.missingVersion }
        let corrected = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !corrected.isEmpty else { throw TranscriptError.invalidSegment }
        guard corrected != version.segments[index].text else { return }
        version.id = UUID(); version.createdAt = Date(); version.origin = "Correction manuelle"
        version.segments[index].text = corrected
        // The original word tokens no longer describe the edited text. Keeping them would let a
        // later diarization rebuild this segment from stale words and silently lose the correction.
        version.segments[index].words = nil
        transcripts.append(version); selectedTranscriptID = version.id
        markEdited("selection")
    }
}

extension TranscriptSegment {
    /// The same passage with word times that are safe to store: every word lies inside the
    /// passage, ends after it starts and follows the previous one. Words without a usable time
    /// or text are dropped; when none is left the passage keeps its text without word times.
    public func withSanitizedWords() -> TranscriptSegment {
        guard let words else { return self }
        var copy = self
        var cleaned: [TranscriptWord] = []
        cleaned.reserveCapacity(words.count)
        var floor = start
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite else { continue }
            let wordStart = min(max(word.start, floor), end)
            let wordEnd = min(max(word.end, wordStart), end)
            cleaned.append(TranscriptWord(start: wordStart, end: wordEnd, text: word.text))
            floor = wordStart
        }
        copy.words = cleaned.isEmpty ? nil : cleaned
        return copy
    }
}
