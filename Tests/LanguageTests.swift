import Foundation
import Testing
@testable import TembraCore

struct LanguageTests {
    func session() -> Session {
        var session = Session(title: "Essai fictif")
        session.state = .saved; session.duration = 30; session.audioSHA256 = "test-hash"
        return session
    }

    @Test func deviceRegionComesFirstAmongTranscriberLocales() {
        #expect(SpeechLanguage.german.candidates(region: "CH").first == "de-CH")
        #expect(SpeechLanguage.german.candidates(region: "FR").first == "de-DE")
        #expect(SpeechLanguage.french.candidates(region: "CH") == ["fr-CH", "fr-FR", "fr-BE", "fr-CA"])
        #expect(SpeechLanguage.english.candidates(region: nil).first == "en-US")
        #expect(SpeechLanguage.portuguesePortugal.candidates(region: "BR") == ["pt-PT"])
    }

    @Test func deviceLanguageSelectsTheDefault() {
        #expect(SpeechLanguage.deviceDefault(preferred: ["de-CH"]) == .german)
        #expect(SpeechLanguage.deviceDefault(preferred: ["pt-PT"]) == .portuguesePortugal)
        #expect(SpeechLanguage.deviceDefault(preferred: ["pt-BR"]) == .portugueseBrazil)
        #expect(SpeechLanguage.deviceDefault(preferred: ["nl-NL", "it-IT"]) == .italian)
        #expect(SpeechLanguage.deviceDefault(preferred: ["nl-NL"]) == .english)
    }

    @Test func localeIdentifiersMapBackToTheirLanguage() {
        #expect(SpeechLanguage(localeIdentifier: "de-CH") == .german)
        #expect(SpeechLanguage(localeIdentifier: "pt-BR") == .portugueseBrazil)
        #expect(SpeechLanguage(localeIdentifier: "pt-PT") == .portuguesePortugal)
        #expect(SpeechLanguage(localeIdentifier: "es-MX") == .spanish)
        #expect(SpeechLanguage(localeIdentifier: "nl-NL") == nil)
    }

    @Test func transcriptKeepsItsLanguageThroughCorrections() throws {
        var value = session()
        let job = try value.beginTranscription(language: "de-CH")
        let segment = TranscriptSegment(start: 1, end: 4, text: "Der Termin ist am Montag.")
        try value.updateTranscription(jobID: job.id, segment: segment)
        let transcript = try value.completeTranscription(jobID: job.id)
        #expect(transcript.language == "de-CH")
        #expect(transcript.origin == "Apple SpeechTranscriber · de-CH")
        try value.correctSegment(transcriptID: transcript.id, segmentID: segment.id, text: "Der Termin ist am Dienstag.")
        #expect(value.currentTranscript?.speechLanguage == .german)
        let decoded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(value))
        #expect(decoded.currentTranscript?.language == "de-CH")
    }

    @Test func earlierTranscriptsAreFrench() throws {
        var value = session()
        value.transcripts = [Transcript(segments: [.init(start: 0, end: 1, text: "Bonjour")], origin: "Apple SpeechTranscriber · français")]
        #expect(value.currentTranscript?.speechLanguage == .french)
        let request = try AnalysisRequest(session: value)
        #expect(request.language == .french)
        #expect(request.instructions.contains("Réponds uniquement en français, avec l’objet JSON demandé."))
    }

    @Test func summaryIsWrittenInTheSessionLanguage() throws {
        var value = session()
        var transcript = Transcript(segments: [.init(start: 0, end: 1, text: "Buongiorno")])
        transcript.language = "it-CH"
        value.transcripts = [transcript]
        let request = try AnalysisRequest(session: value)
        #expect(request.language == .italian)
        #expect(request.instructions.contains("rédige tout le compte rendu en italien"))
        #expect(!request.instructions.contains("{ANSWER}"))
    }

    @Test func originsAreDisplayedFromStableTokens() {
        #expect(TranscriptOrigin.display(nil) == "Transcription")
        #expect(TranscriptOrigin.display("Correction manuelle") == "Correction manuelle")
        #expect(TranscriptOrigin.display("Inconnu · voix FluidAudio") == "Inconnu · voix FluidAudio")
        #expect(TranscriptOrigin.display("Apple SpeechTranscriber · de-CH").hasPrefix("Apple SpeechTranscriber · "))
        #expect(TranscriptOrigin.display("Apple SpeechTranscriber · de-CH") != "Apple SpeechTranscriber · de-CH")
    }
}
