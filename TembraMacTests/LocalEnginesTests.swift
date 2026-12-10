import Foundation
import Testing

private actor CollectedSpeech {
    var segments: [TranscriptSegment] = []
    func receive(_ event: LocalSpeechEvent) {
        if case .segment(let segment) = event { segments.append(segment) }
    }
}

/// Same synthetic French sentence as the iPhone integration tests, spoken and processed on this Mac.
/// The first run downloads the Apple French model and the Community-1 models (about 25 Mo).
struct LocalEnginesTests {

    @Test func appleSpeechTranscribesFrenchOnThisMac() async throws {
        let engine = AppleSpeechEngine()
        let availability = await engine.availability(for: .french)
        try #require(availability.status != .unavailable, "\(availability.detail)")
        let locale = try #require(await engine.locale(for: .french))
        let collected = CollectedSpeech()
        let speech = try #require(try await SyntheticFrenchSpeech.make(), "No French voice on this Mac")
        defer { try? FileManager.default.removeItem(at: speech.url) }
        try await engine.transcribe(url: speech.url, locale: locale) { event in await collected.receive(event) }
        let segments = await collected.segments
        let text = segments.map(\.text).joined(separator: " ").lowercased()
        print("TEMBRA_MAC_TRANSCRIPT: \(text)")
        #expect(text.contains("bonjour"))
        #expect(text.contains("réunion"))
        #expect(segments.allSatisfy { $0.start >= 0 && $0.end >= $0.start && ($0.words?.isEmpty == false) })
    }

    @Test func fluidAudioDiarizesOnThisMac() async throws {
        let speech = try #require(try await SyntheticFrenchSpeech.make(), "No French voice on this Mac")
        defer { try? FileManager.default.removeItem(at: speech.url) }
        let turns = try await FluidAudioDiarizationEngine().diarize(url: speech.url) { _ in }
        print("TEMBRA_MAC_DIARIZATION: \(turns.count) tours")
        #expect(!turns.isEmpty)
        #expect(turns.allSatisfy { !$0.engineSpeakerID.isEmpty && $0.start >= 0 && $0.end > $0.start && $0.end <= speech.duration + 0.5 })
        // The recording has a single voice: no second speaker is invented to reach a minimum.
        #expect(Set(turns.map(\.engineSpeakerID)).count == 1)
    }

    /// The choice survives where no keychain is available (this test bundle has none of its
    /// own), and a build with one reads back what it stored.
    @Test func privacyLockChoiceIsReadBackAsStored() throws {
        let suite = "tembra.tests.lock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { PrivacyLockStore.save(false, defaults: defaults); defaults.removePersistentDomain(forName: suite) }
        PrivacyLockStore.save(true, defaults: defaults)
        #expect(PrivacyLockStore.load(defaults: defaults) == true)
        PrivacyLockStore.save(false, defaults: defaults)
        #expect(PrivacyLockStore.load(defaults: defaults) == false)
    }
}
