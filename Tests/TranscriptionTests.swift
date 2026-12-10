import Foundation
import Testing
@testable import TembraCore

struct TranscriptionTests {
    func session() -> Session {
        var session = Session(title: "Essai fictif")
        session.state = .saved; session.duration = 30; session.audioSHA256 = "test-hash"
        return session
    }
    @Test func oldSchemaStillLoads() throws {
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session())) as! [String: Any]
        old.removeValue(forKey: "selectedTranscriptID"); old.removeValue(forKey: "transcriptionJobs"); old.removeValue(forKey: "diarizationJobs")
        let decoded = try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.transcriptionJobs == nil); #expect(decoded.diarizationJobs == nil); #expect(decoded.currentTranscript == nil)
        #expect(decoded.writingToolsDrafts == nil)
    }
    @Test func cancelledPartialSurvivesRelaunchAndRejectsLateEvents() throws {
        var value = session()
        let job = try value.beginTranscription()
        let segment = TranscriptSegment(start: 1, end: 4, text: "Un passage conservé.")
        try value.updateTranscription(jobID: job.id, segment: segment)
        try value.updateTranscription(jobID: job.id, stage: .interrupted)
        var loaded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(value))
        #expect(loaded.latestTranscriptionJob?.segments == [segment])
        #expect(loaded.currentTranscript == nil)
        #expect(throws: TranscriptError.self) { try loaded.completeTranscription(jobID: job.id) }
        let next = try loaded.beginTranscription()
        #expect(next.id != job.id)
        #expect(loaded.transcriptionJobs?.first?.segments == [segment])
        #expect(throws: TranscriptError.self) { try loaded.updateTranscription(jobID: job.id, segment: segment) }
    }
    @Test func correctionAndRegenerationPreserveSelectedVersion() throws {
        var value = session(); let job = try value.beginTranscription()
        let segment = TranscriptSegment(start: 1, end: 4, text: "Le prix est dix.")
        try value.updateTranscription(jobID: job.id, segment: segment)
        let first = try value.completeTranscription(jobID: job.id)
        try value.correctSegment(transcriptID: first.id, segmentID: segment.id, text: "Le prix est deux.")
        let corrected = try #require(value.currentTranscript)
        #expect(value.transcripts.first == first)
        #expect(corrected.id != first.id)
        #expect(value.matches("deux")); #expect(!value.matches("dix"))
        #expect(TextExport.transcript(value).contains("deux"))
        let next = try value.beginTranscription()
        let candidate = try value.completeTranscription(jobID: next.id)
        #expect(value.currentTranscript == corrected)
        try value.selectTranscript(candidate.id)
        #expect(value.currentTranscript?.segments.isEmpty == true)
        #expect(TextExport.transcript(value).contains("Aucune parole reconnue"))
        try value.selectTranscript(first.id)
        #expect(value.currentTranscript == first)
    }
    @Test func invalidInputCannotCreateCompletedTranscript() throws {
        var value = session(); let job = try value.beginTranscription()
        #expect(throws: TranscriptError.self) { try value.beginTranscription() }
        for segment in [TranscriptSegment(start: -1, end: 2, text: "Test"), .init(start: 1, end: 99, text: "Test"), .init(start: 1, end: 2, text: " "), .init(start: .nan, end: 2, text: "Test")] {
            #expect(throws: TranscriptError.self) { try value.updateTranscription(jobID: job.id, segment: segment) }
        }
        value.audioSHA256 = "changed"
        #expect(throws: TranscriptError.self) { try value.completeTranscription(jobID: job.id) }
        #expect(value.transcripts.isEmpty)
    }
    @Test func staleEditorCannotOverwriteSelection() throws {
        var value = session(); let job = try value.beginTranscription()
        let segment = TranscriptSegment(start: 0, end: 1, text: "Bonjour")
        try value.updateTranscription(jobID: job.id, segment: segment)
        let original = try value.completeTranscription(jobID: job.id)
        try value.correctSegment(transcriptID: original.id, segmentID: segment.id, text: "Bonsoir")
        #expect(throws: TranscriptError.self) { try value.correctSegment(transcriptID: original.id, segmentID: segment.id, text: "Écrasement") }
        #expect(value.currentTranscript?.segments.first?.text == "Bonsoir")
    }

    @Test func diarizationSplitsTimedWordsAndPreservesSource() throws {
        var value = session()
        let source = Transcript(
            segments: [
                TranscriptSegment(
                    start: 0,
                    end: 4,
                    text: "Bonjour Marie.",
                    words: [
                        TranscriptWord(start: 0, end: 1.5, text: "Bonjour"),
                        TranscriptWord(start: 2, end: 4, text: "Marie.")
                    ]
                )
            ],
            origin: "Apple SpeechTranscriber · français"
        )
        value.transcripts = [source]
        value.selectedTranscriptID = source.id
        let job = try value.beginDiarization()
        let result = try value.completeDiarization(
            jobID: job.id,
            turns: [
                SpeakerTurn(engineSpeakerID: "S1", start: 0, end: 1.7, confidence: 0.9),
                SpeakerTurn(engineSpeakerID: "S2", start: 1.8, end: 4.2, confidence: 0.8)
            ]
        )
        #expect(value.transcripts.first == source)
        #expect(value.currentTranscript?.id == result.id)
        #expect(result.segments.map(\.text) == ["Bonjour", "Marie."])
        #expect(Set(result.segments.compactMap(\.speakerID)).count == 2)
        #expect(value.speakers.map(\.label) == ["Intervenant 1", "Intervenant 2"])
        #expect(value.latestDiarizationJob?.stage == .completed)
    }

    @Test func ambiguousOverlapRemainsUnassignedAndManualCorrectionCreatesVersion() throws {
        var value = session()
        let source = Transcript(segments: [.init(start: 0, end: 2, text: "Oui.")])
        value.transcripts = [source]
        value.selectedTranscriptID = source.id
        let job = try value.beginDiarization()
        let result = try value.completeDiarization(
            jobID: job.id,
            turns: [
                SpeakerTurn(engineSpeakerID: "S1", start: 0, end: 2),
                SpeakerTurn(engineSpeakerID: "S2", start: 0, end: 2)
            ]
        )
        #expect(result.segments.first?.speakerID == nil)
        let person = try #require(value.speakers.first)
        let segment = try #require(value.currentTranscript?.segments.first)
        try value.assignSpeaker(transcriptID: result.id, segmentID: segment.id, speakerID: person.id)
        #expect(value.transcripts.count == 3)
        #expect(value.currentTranscript?.segments.first?.speakerID == person.id)
        #expect(value.currentTranscript?.origin == "Correction des intervenants")
    }

    @Test func diarizationAcceptsAnUnassignedFirstWord() throws {
        var value = session()
        let source = Transcript(
            segments: [
                TranscriptSegment(
                    start: 0,
                    end: 4,
                    text: "Alors bonjour",
                    words: [
                        TranscriptWord(start: 0, end: 0.4, text: "Alors"),
                        TranscriptWord(start: 1, end: 2, text: "bonjour")
                    ]
                )
            ]
        )
        value.transcripts = [source]
        value.selectedTranscriptID = source.id

        let job = try value.beginDiarization()
        let result = try value.completeDiarization(
            jobID: job.id,
            turns: [SpeakerTurn(engineSpeakerID: "S1", start: 0.8, end: 3)]
        )

        #expect(result.segments.map(\.text) == ["Alors", "bonjour"])
        #expect(result.segments[0].speakerID == nil)
        #expect(result.segments[1].speakerID != nil)
    }

    @Test func speakerAssignmentAndNamingSurviveLibraryReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SessionStore(root: root)
        var value = session()
        let first = Speaker(id: UUID(), label: "Intervenant 1")
        let second = Speaker(id: UUID(), label: "Intervenant 2")
        value.speakers = [first, second]
        let original = Transcript(segments: [
            .init(start: 0, end: 2, text: "Bonjour.", speakerID: first.id),
            .init(start: 3, end: 5, text: "Le devis.", speakerID: first.id)
        ])
        value.transcripts = [original]
        value.selectedTranscriptID = original.id
        try store.save(value)

        value = try store.load(value.id)
        try value.assignSpeaker(transcriptID: original.id, segmentID: original.segments[0].id, speakerID: second.id)
        try store.save(value)
        value = try #require(store.list().sessions.first)
        let assigned = try #require(value.currentTranscript)
        #expect(assigned.segments.map(\.speakerID) == [second.id, first.id])
        #expect(value.transcripts.first == original)

        // A second edit uses the newly selected version, as does the refreshed menu.
        try value.assignSpeaker(transcriptID: assigned.id, segmentID: original.segments[1].id, speakerID: second.id)
        try value.renameSpeaker(second.id, name: "  Marie  ")
        try store.save(value)
        value = try #require(store.list().sessions.first)
        #expect(value.currentTranscript?.segments.map(\.speakerID) == [second.id, second.id])
        #expect(value.speakers.first(where: { $0.id == second.id })?.displayName == "Marie")
        #expect(value.speakers.contains(first))
        #expect(TextExport.transcript(value).components(separatedBy: "Marie").count == 3)
        #expect(value.transcripts.first == original)
    }

    @Test func diarizationRejectsChangedAudioAndInvalidTurns() throws {
        var value = session()
        value.transcripts = [Transcript(segments: [.init(start: 0, end: 2, text: "Test")])]
        let job = try value.beginDiarization()
        #expect(throws: SpeakerDiarizationError.self) {
            try value.completeDiarization(jobID: job.id, turns: [.init(engineSpeakerID: "S1", start: -1, end: 2)])
        }
        value.audioSHA256 = "changed"
        #expect(throws: SpeakerDiarizationError.self) {
            try value.completeDiarization(jobID: job.id, turns: [.init(engineSpeakerID: "S1", start: 0, end: 2)])
        }
        #expect(value.transcripts.count == 1)
    }

    @Test func diarizationPreservesManualTextCorrection() throws {
        var value = session()
        let original = Transcript(
            segments: [
                TranscriptSegment(
                    start: 0,
                    end: 3,
                    text: "texte reconnu",
                    words: [
                        TranscriptWord(start: 0, end: 1, text: "texte"),
                        TranscriptWord(start: 1.1, end: 2.5, text: "reconnu")
                    ]
                )
            ],
            sourceAudioSHA256: value.audioSHA256
        )
        value.transcripts = [original]
        value.selectedTranscriptID = original.id
        try value.correctSegment(transcriptID: original.id, segmentID: original.segments[0].id, text: "texte corrigé manuellement")
        let corrected = try #require(value.currentTranscript)
        #expect(corrected.segments[0].words == nil)

        let job = try value.beginDiarization()
        let result = try value.completeDiarization(
            jobID: job.id,
            turns: [SpeakerTurn(engineSpeakerID: "S1", start: 0, end: 3)]
        )
        #expect(result.segments.map(\.text) == ["texte corrigé manuellement"])
        #expect(value.transcripts.contains(where: { $0.id == corrected.id }))
    }
}
