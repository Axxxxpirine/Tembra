import Foundation

public enum DeviceLabel {
    #if os(macOS)
    /// Stored identifier (`Session.recordedOn`): never localize.
    public static let family = "Mac"
    #else
    /// Stored identifier (`Session.recordedOn`): never localize.
    public static let family = "iPhone"
    #endif
}

extension Session {
    public mutating func markEdited(_ field: String, at date: Date = Date()) {
        if editedAt == nil { editedAt = [:] }
        editedAt?[field] = date
    }

    /// Combines two copies of the same session edited on different devices.
    ///
    /// Transcripts, speakers, analyses and jobs are only ever appended by the app, so every
    /// item present on either side is kept. Values edited in place (title, selection, speaker
    /// names, analysis corrections) each keep their most recent edit; other values come from
    /// the most recently saved copy. The local audio fields always win: the recording itself
    /// never changes after sealing.
    public func merged(with other: Session) -> Session {
        guard other.id == id else { return self }
        let otherIsNewer = (other.updatedAt ?? .distantPast) > (updatedAt ?? .distantPast)
        func otherWins(_ field: String) -> Bool {
            let mine = editedAt?[field], theirs = other.editedAt?[field]
            if mine == nil, theirs == nil { return otherIsNewer }
            return (theirs ?? .distantPast) > (mine ?? .distantPast)
        }
        let newer = otherIsNewer ? other : self
        let older = otherIsNewer ? self : other

        var result = newer
        result.audioFilename = audioFilename
        result.audioBytes = audioSHA256 == nil ? other.audioBytes : audioBytes
        result.audioSHA256 = audioSHA256 ?? other.audioSHA256
        result.duration = audioSHA256 == nil ? other.duration : duration
        result.recordedOn = recordedOn ?? other.recordedOn
        result.updatedAt = newer.updatedAt ?? older.updatedAt
        result.title = otherWins("title") ? other.title : title
        if editedAt != nil || other.editedAt != nil {
            result.editedAt = (editedAt ?? [:]).merging(other.editedAt ?? [:]) { max($0, $1) }
        }

        let theirSpeakers = Dictionary(other.speakers.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let mySpeakers = Dictionary(speakers.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        result.speakers = Self.union(newer.speakers, older.speakers).map { person in
            guard let mine = mySpeakers[person.id], let theirs = theirSpeakers[person.id] else { return person }
            return otherWins("speaker.\(person.id.uuidString)") ? theirs : mine
        }
        let theirAnalyses = Dictionary(other.analyses.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let myAnalyses = Dictionary(analyses.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        result.analyses = Self.union(newer.analyses, older.analyses)
            .map { item in
                guard let mine = myAnalyses[item.id], let theirs = theirAnalyses[item.id] else { return item }
                return otherWins("analysis.\(item.id.uuidString)") ? theirs : mine
            }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        result.transcripts = Self.union(newer.transcripts, older.transcripts)
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
        result.transcriptionJobs = Self.mergeJobs(newer.transcriptionJobs, older.transcriptionJobs, startedAt: \.startedAt, rank: Self.rank)
        result.diarizationJobs = Self.mergeJobs(newer.diarizationJobs, older.diarizationJobs, startedAt: \.startedAt, rank: Self.rank)
        if newer.writingToolsDrafts == nil { result.writingToolsDrafts = older.writingToolsDrafts }

        let preferred = otherWins("selection") ? other.selectedTranscriptID : selectedTranscriptID
        let fallback = otherWins("selection") ? selectedTranscriptID : other.selectedTranscriptID
        result.selectedTranscriptID = [preferred, fallback].compactMap { $0 }
            .first { id in result.transcripts.contains { $0.id == id } }
        return result
    }

    /// Keeps the newer copy of shared items, in the newer copy's order, then appends the rest.
    private static func union<Item: Identifiable>(_ newer: [Item], _ older: [Item]) -> [Item] where Item.ID == UUID {
        // A damaged or hand-edited record may repeat an identifier: keep its first copy only.
        var known = Set<UUID>()
        return (newer + older).filter { known.insert($0.id).inserted }
    }

    /// Jobs are only advanced by the device running them, so the most advanced copy is the latest one.
    private static func mergeJobs<Job: Identifiable>(
        _ newer: [Job]?, _ older: [Job]?,
        startedAt: KeyPath<Job, Date>,
        rank: (Job) -> (Int, Date, Int, Double)
    ) -> [Job]? where Job.ID == UUID {
        guard newer != nil || older != nil else { return nil }
        var byID: [UUID: Job] = [:]
        for job in (older ?? []) + (newer ?? []) {
            if let existing = byID[job.id], rank(existing) > rank(job) { continue }
            byID[job.id] = job
        }
        return byID.values.sorted { ($0[keyPath: startedAt], $0.id.uuidString) < ($1[keyPath: startedAt], $1.id.uuidString) }
    }

    private static func rank(_ job: TranscriptionJob) -> (Int, Date, Int, Double) {
        (job.stage.isActive ? 0 : 1, job.completedAt ?? .distantPast, job.segments.count, 0)
    }

    private static func rank(_ job: DiarizationJob) -> (Int, Date, Int, Double) {
        (job.stage.isActive ? 0 : 1, job.completedAt ?? .distantPast, job.turns.count, job.progress)
    }
}
