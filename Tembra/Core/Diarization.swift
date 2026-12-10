import Foundation

public enum DiarizationStage: String, Codable, Sendable {
    case checking, preparingModels, processing, aligning, completed, cancelled, interrupted, failed

    public var isActive: Bool {
        self == .checking || self == .preparingModels || self == .processing || self == .aligning
    }

    public var label: String {
        switch self {
        case .checking: String(localized: "Vérification de l’audio")
        case .preparingModels: String(localized: "Préparation du détecteur de voix")
        case .processing:
            #if os(macOS)
            String(localized: "Détection des intervenants sur ce Mac")
            #else
            String(localized: "Détection des intervenants sur cet iPhone")
            #endif
        case .aligning: String(localized: "Raccord avec la transcription")
        case .completed: String(localized: "Intervenants détectés")
        case .cancelled: String(localized: "Détection annulée")
        case .interrupted: String(localized: "Détection interrompue")
        case .failed: String(localized: "Détection non terminée")
        }
    }
}

public struct SpeakerTurn: Codable, Sendable, Equatable {
    public var engineSpeakerID: String
    public var start: Double
    public var end: Double
    public var confidence: Double?

    public init(engineSpeakerID: String, start: Double, end: Double, confidence: Double? = nil) {
        self.engineSpeakerID = engineSpeakerID
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

public struct DiarizationJob: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var startedAt = Date()
    public var stage: DiarizationStage = .checking
    public var sourceAudioSHA256: String
    public var sourceTranscriptID: UUID
    public var progress: Double = 0
    public var turns: [SpeakerTurn] = []
    public var resultTranscriptID: UUID?
    public var message: String?
    public var completedAt: Date?
    public var deviceID: String?
}

public enum SpeakerDiarizationError: LocalizedError {
    case busy, missingTranscript, unfinalizedAudio, staleJob, invalidResult, missingSpeaker

    public var errorDescription: String? {
        switch self {
        case .busy: String(localized: "Une détection des intervenants est déjà en cours.")
        case .missingTranscript: String(localized: "Terminez d’abord la transcription locale de cette séance.")
        case .unfinalizedAudio: String(localized: "L’audio doit être finalisé et vérifié avant de distinguer les voix.")
        case .staleJob: String(localized: "Ce traitement ne correspond plus à l’audio ou à la transcription source.")
        case .invalidResult: String(localized: "Le détecteur a renvoyé des plages de voix invalides. La transcription existante est conservée.")
        case .missingSpeaker: String(localized: "Cet intervenant n’est plus disponible dans cette version.")
        }
    }
}

extension Session {
    public var latestDiarizationJob: DiarizationJob? { diarizationJobs?.last }

    public mutating func beginDiarization(deviceID: String? = nil) throws -> DiarizationJob {
        guard latestDiarizationJob?.stage.isActive != true else { throw SpeakerDiarizationError.busy }
        guard state == .saved || state == .interrupted, duration > 0, let hash = audioSHA256 else {
            throw SpeakerDiarizationError.unfinalizedAudio
        }
        guard let transcript = currentTranscript else { throw SpeakerDiarizationError.missingTranscript }
        var job = DiarizationJob(sourceAudioSHA256: hash, sourceTranscriptID: transcript.id)
        job.deviceID = deviceID
        if diarizationJobs == nil { diarizationJobs = [] }
        diarizationJobs?.append(job)
        return job
    }

    public mutating func updateDiarization(
        jobID: UUID,
        stage: DiarizationStage? = nil,
        progress: Double? = nil,
        message: String? = nil
    ) throws {
        guard var job = latestDiarizationJob, job.id == jobID, job.stage.isActive,
              job.sourceAudioSHA256 == audioSHA256,
              transcripts.contains(where: { $0.id == job.sourceTranscriptID }) else {
            throw SpeakerDiarizationError.staleJob
        }
        if let stage {
            job.stage = stage
            if !stage.isActive { job.completedAt = Date() }
        }
        if let progress { job.progress = min(1, max(0, progress.isFinite ? progress : 0)) }
        job.message = message
        if let index = diarizationJobs?.indices.last { diarizationJobs?[index] = job }
    }

    /// The transcript a running diarization will attribute, for `SpeakerAttribution.prepare`.
    public func diarizationSource(jobID: UUID) -> Transcript? {
        guard let job = latestDiarizationJob, job.id == jobID else { return nil }
        return transcripts.first { $0.id == job.sourceTranscriptID }
    }

    @discardableResult
    public mutating func completeDiarization(jobID: UUID, turns: [SpeakerTurn]) throws -> Transcript {
        guard let source = diarizationSource(jobID: jobID) else { throw SpeakerDiarizationError.staleJob }
        return try completeDiarization(jobID: jobID, prepared: SpeakerAttribution.prepare(source, turns: turns, duration: duration))
    }

    /// Installs an attribution computed beforehand (possibly off the main thread). The job, the
    /// audio and the source transcript are checked again here, against the current session.
    @discardableResult
    public mutating func completeDiarization(jobID: UUID, prepared: PreparedDiarization) throws -> Transcript {
        guard var job = latestDiarizationJob, job.id == jobID, job.stage.isActive,
              job.sourceAudioSHA256 == audioSHA256, job.sourceTranscriptID == prepared.sourceTranscriptID,
              let source = transcripts.first(where: { $0.id == job.sourceTranscriptID }) else {
            throw SpeakerDiarizationError.staleJob
        }
        let attributed = prepared.transcript
        speakers.append(contentsOf: prepared.speakers)
        transcripts.append(attributed)
        if selectedTranscriptID == nil || (selectedTranscriptID == source.id && !source.segments.contains(where: { $0.speakerID != nil })) {
            selectedTranscriptID = attributed.id
            markEdited("selection")
        }

        job.stage = .completed
        job.progress = 1
        job.turns = prepared.turns
        job.resultTranscriptID = attributed.id
        job.completedAt = Date()
        job.message = String(localized: "\(prepared.speakers.count) intervenants détectés. Attribution à vérifier.")
        if let index = diarizationJobs?.indices.last { diarizationJobs?[index] = job }
        return attributed
    }

    public mutating func renameSpeaker(_ id: UUID, name: String) throws {
        guard let index = speakers.firstIndex(where: { $0.id == id }) else { throw SpeakerDiarizationError.missingSpeaker }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        speakers[index].name = clean.isEmpty ? nil : clean
        markEdited("speaker.\(id.uuidString)")
    }

    public mutating func assignSpeaker(transcriptID: UUID, segmentID: UUID, speakerID: UUID?) throws {
        guard var version = currentTranscript, version.id == transcriptID else { throw TranscriptError.changedTranscript }
        guard speakerID.map({ id in speakers.contains { $0.id == id } }) ?? true else { throw SpeakerDiarizationError.missingSpeaker }
        guard let index = version.segments.firstIndex(where: { $0.id == segmentID }) else { throw TranscriptError.missingVersion }
        guard version.segments[index].speakerID != speakerID else { return }
        version.id = UUID(); version.createdAt = Date(); version.origin = "Correction des intervenants"
        version.segments[index].speakerID = speakerID
        transcripts.append(version); selectedTranscriptID = version.id
        markEdited("selection")
    }

    public mutating func mergeSpeaker(transcriptID: UUID, sourceID: UUID, targetID: UUID) throws {
        guard sourceID != targetID,
              speakers.contains(where: { $0.id == sourceID }),
              speakers.contains(where: { $0.id == targetID }) else { throw SpeakerDiarizationError.missingSpeaker }
        guard var version = currentTranscript, version.id == transcriptID else { throw TranscriptError.changedTranscript }
        guard version.segments.contains(where: { $0.speakerID == sourceID }) else { throw SpeakerDiarizationError.missingSpeaker }
        version.id = UUID(); version.createdAt = Date(); version.origin = "Fusion d’intervenants"
        for index in version.segments.indices where version.segments[index].speakerID == sourceID {
            version.segments[index].speakerID = targetID
        }
        transcripts.append(version); selectedTranscriptID = version.id
        markEdited("selection")
    }
}

/// Result of attributing one transcript, ready to be installed into its session.
public struct PreparedDiarization: Sendable {
    public let sourceTranscriptID: UUID
    public let turns: [SpeakerTurn]
    public let speakers: [Speaker]
    public let transcript: Transcript
}

public enum SpeakerAttribution {
    public static func validated(_ turns: [SpeakerTurn], duration: Double) throws -> [SpeakerTurn] {
        let sorted = turns.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }
        guard sorted.allSatisfy({ turn in
            !turn.engineSpeakerID.isEmpty && turn.start.isFinite && turn.end.isFinite &&
            turn.start >= 0 && turn.end > turn.start && turn.end <= duration + 0.5 &&
            (turn.confidence.map { $0.isFinite } ?? true)
        }) else { throw SpeakerDiarizationError.invalidResult }
        return sorted
    }

    /// Validates the turns, names the voices in order of appearance and attributes every
    /// passage of `source`. Pure: safe to run off the main thread on a long session.
    public static func prepare(_ source: Transcript, turns: [SpeakerTurn], duration: Double) throws -> PreparedDiarization {
        let validTurns = try validated(turns, duration: duration)
        guard !validTurns.isEmpty else { throw SpeakerDiarizationError.invalidResult }
        var known = Set<String>()
        let orderedEngineIDs = validTurns.map(\.engineSpeakerID).filter { known.insert($0).inserted }
        let newSpeakers = orderedEngineIDs.enumerated().map { index, _ in
            Speaker(id: UUID(), label: String(localized: "Intervenant \(index + 1)"), name: nil)
        }
        let mapping = Dictionary(zip(orderedEngineIDs, newSpeakers.map(\.id)), uniquingKeysWith: { first, _ in first })
        var attributed = apply(source, turns: validTurns, speakerIDs: mapping)
        attributed.id = UUID()
        attributed.createdAt = Date()
        attributed.origin = "\(source.origin ?? "Transcription") · voix FluidAudio"
        return PreparedDiarization(sourceTranscriptID: source.id, turns: validTurns, speakers: newSpeakers, transcript: attributed)
    }

    public static func apply(_ transcript: Transcript, turns: [SpeakerTurn], speakerIDs: [String: UUID]) -> Transcript {
        let index = TurnIndex(turns)
        var result = transcript
        result.segments = transcript.segments.flatMap { segment in
            guard let words = segment.words, !words.isEmpty else {
                var copy = segment
                copy.speakerID = index.bestSpeaker(start: segment.start, end: segment.end).flatMap { speakerIDs[$0] }
                return [copy]
            }

            let assignments = words.map { word in
                index.bestSpeaker(start: word.start, end: word.end).flatMap { speakerIDs[$0] }
            }
            var groups: [(speakerID: UUID?, words: [TranscriptWord])] = []
            for (word, speakerID) in zip(words, assignments) {
                if let lastIndex = groups.indices.last,
                   groups[lastIndex].speakerID == speakerID {
                    groups[lastIndex].words.append(word)
                } else {
                    groups.append((speakerID, [word]))
                }
            }
            let split = groups.compactMap { group -> TranscriptSegment? in
                guard let first = group.words.first, let last = group.words.last else { return nil }
                let text = joined(group.words.map(\.text))
                guard !text.isEmpty else { return nil }
                return TranscriptSegment(start: first.start, end: last.end, text: text, speakerID: group.speakerID, words: group.words)
            }
            return split.isEmpty ? [segment] : split
        }
        return result
    }

    /// Turns ordered by start, with the furthest end reached so far. A word only looks at the
    /// turns that can overlap it (a binary search, then a short walk) instead of at every turn:
    /// an hour of speech costs about W·log T comparisons rather than W × T.
    struct TurnIndex {
        private let turns: [SpeakerTurn]
        private let reach: [Double]

        init(_ unordered: [SpeakerTurn]) {
            let ordered = zip(unordered, unordered.dropFirst()).allSatisfy { $0.start <= $1.start }
            turns = ordered ? unordered : unordered.sorted { $0.start < $1.start }
            var furthest = -Double.infinity
            reach = turns.map { turn in furthest = max(furthest, turn.end); return furthest }
        }

        /// The voice that clearly dominates `start..<end`, nil when none or when two are close.
        func bestSpeaker(start: Double, end: Double) -> String? {
            guard end > start else { return nil }
            // First turn that may still be speaking at `start`: every earlier one ended before.
            var low = 0, high = turns.count
            while low < high {
                let middle = (low + high) / 2
                if reach[middle] > start { high = middle } else { low = middle + 1 }
            }
            var scores: [String: Double] = [:]
            var position = low
            while position < turns.count, turns[position].start < end {
                let turn = turns[position]
                let overlap = max(0, min(end, turn.end) - max(start, turn.start))
                if overlap > 0 { scores[turn.engineSpeakerID, default: 0] += overlap }
                position += 1
            }
            var first: (key: String, value: Double)?, second: (key: String, value: Double)?
            func precedes(_ lhs: (key: String, value: Double), _ rhs: (key: String, value: Double)) -> Bool {
                lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
            }
            for score in scores {
                if first.map({ precedes(score, $0) }) ?? true { second = first; first = score }
                else if second.map({ precedes(score, $0) }) ?? true { second = score }
            }
            guard let first, first.value > 0 else { return nil }
            if let second, second.value > 0, first.value < second.value * 1.15 { return nil }
            return first.key
        }
    }

    private static func joined(_ tokens: [String]) -> String {
        var result = ""
        let noLeadingSpace = CharacterSet(charactersIn: ".,;:!?)]}»")
        for token in tokens.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter({ !$0.isEmpty }) {
            guard !result.isEmpty else { result = token; continue }
            let first = token.unicodeScalars.first
            let attaches = first.map(noLeadingSpace.contains) ?? false || result.hasSuffix("'") || result.hasSuffix("’") || result.hasSuffix("-")
            result += attaches ? token : " \(token)"
        }
        return result
    }
}
