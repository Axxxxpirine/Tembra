import Foundation

public enum CaptureState: String, Codable, Sendable {
    case recording, paused, interrupted, saved, failed
    public var label: String {
        switch self {
        case .recording: String(localized: "Enregistrement")
        case .paused: String(localized: "En pause")
        case .interrupted: String(localized: "Capture interrompue")
        case .saved: String(localized: "Enregistré", comment: "Capture state: the recording is saved.")
        case .failed: String(localized: "À vérifier")
        }
    }
}

public struct TranscriptWord: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String
    public init(start: Double, end: Double, text: String) {
        self.start = start; self.end = end; self.text = text
    }
}
public struct TranscriptSegment: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var text: String
    public var speakerID: UUID?
    public var words: [TranscriptWord]?
    public init(id: UUID = UUID(), start: Double, end: Double, text: String, speakerID: UUID? = nil, words: [TranscriptWord]? = nil) {
        self.id = id; self.start = start; self.end = end; self.text = text; self.speakerID = speakerID; self.words = words
    }
}
public struct Speaker: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var label: String
    public var name: String?
    public var displayName: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? label }
}
public struct Transcript: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID = UUID()
    public var createdAt: Date = Date()
    public var segments: [TranscriptSegment]
    public var sourceAudioSHA256: String?
    public var origin: String?
    /// Transcriber locale the text was recognized in ("de-CH"). Absent for earlier, French-only versions.
    public var language: String?
    /// The language of this version, which is also the language of its compte rendu.
    public var speechLanguage: SpeechLanguage { language.flatMap(SpeechLanguage.init(localeIdentifier:)) ?? .french }
}
public struct Finding: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var text: String
    public var sourceIDs: [UUID]
    public var ownerID: UUID?
    public var dueText: String?
}
public struct Analysis: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var transcriptID: UUID
    public var overview: String
    public var topics: [Finding]
    public var decisions: [Finding]
    public var questions: [Finding]
    public var actions: [Finding]
    public var createdAt: Date
    public var provider: String
    public func validate(against transcript: Transcript, speakers: [Speaker]) throws {
        guard transcriptID == transcript.id else { throw StoreError.invalidData }
        let segments = Set(transcript.segments.map(\.id)), people = Set(speakers.map(\.id))
        for item in topics + decisions + questions + actions {
            guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !item.sourceIDs.isEmpty, Set(item.sourceIDs).isSubset(of: segments),
                  item.ownerID.map({ people.contains($0) }) ?? true else { throw StoreError.invalidData }
        }
    }
}
public struct WritingToolsDraft: Codable, Sendable, Equatable {
    public var transcriptID: UUID
    public var text: String
    public var savedAt: Date
    public init(transcriptID: UUID, text: String, savedAt: Date = Date()) {
        self.transcriptID = transcriptID; self.text = text; self.savedAt = savedAt
    }
}
public struct Session: Codable, Identifiable, Sendable, Equatable {
    public var schemaVersion = 1
    public var id: UUID
    public var createdAt: Date
    public var timeZone: String
    public var title: String
    public var state: CaptureState
    public var duration: Double
    public var audioFilename: String
    public var audioBytes: Int64 = 0
    public var audioSHA256: String?
    public var note: String?
    public var speakers: [Speaker] = []
    public var transcripts: [Transcript] = []
    public var analyses: [Analysis] = []
    // Retained only to decode any draft saved by the withdrawn iOS Writing Tools trial.
    public var writingToolsDrafts: [WritingToolsDraft]?
    public var selectedTranscriptID: UUID?
    public var transcriptionJobs: [TranscriptionJob]?
    public var diarizationJobs: [DiarizationJob]?
    /// Stamped on every local change; lets two devices agree on the newer title, names and selection.
    public var updatedAt: Date?
    /// When each field edited in place last changed ("title", "selection", "speaker.<id>",
    /// "analysis.<id>"), so a merge keeps the latest edit of each rather than of the session.
    public var editedAt: [String: Date]?
    /// Device family where the audio was captured ("iPhone", "Mac"). Absent for earlier sessions.
    public var recordedOn: String?
    public var currentTranscript: Transcript? {
        selectedTranscriptID.flatMap { id in transcripts.first { $0.id == id } } ?? transcripts.last
    }
    public var currentAnalysis: Analysis? { analyses.last }
    public var analysisNeedsReview: Bool { currentAnalysis.map { $0.transcriptID != currentTranscript?.id } ?? false }
    public init(id: UUID = UUID(), createdAt: Date = Date(), title: String? = nil) {
        self.id = id; self.createdAt = createdAt; self.timeZone = TimeZone.current.identifier
        self.title = title ?? String(localized: "Séance du \(createdAt.formatted(date: .numeric, time: .shortened))")
        self.state = .recording; self.duration = 0; self.audioFilename = "audio.caf"
    }
    /// Searches the title, the selected transcript and the current report, one text at a time:
    /// nothing is allocated for an empty query or once a match is found.
    public func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        func found(_ text: String) -> Bool { text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        if found(title) { return true }
        if let segments = currentTranscript?.segments, segments.contains(where: { found($0.text) }) { return true }
        guard let analysis = currentAnalysis else { return false }
        return found(analysis.overview) || [analysis.topics, analysis.decisions, analysis.questions, analysis.actions]
            .contains { $0.contains { found($0.text) } }
    }
}
public enum StoreError: LocalizedError {
    case invalidData, unsupportedSchema, missingAudio
    public var errorDescription: String? {
        switch self {
        case .invalidData: String(localized: "Les données de la séance sont invalides. Les fichiers existants ont été conservés.")
        case .unsupportedSchema: String(localized: "Cette séance nécessite une version plus récente de Tembra.")
        case .missingAudio: String(localized: "Le fichier audio est absent ou vide. La séance reste conservée pour vérification.")
        }
    }
}
