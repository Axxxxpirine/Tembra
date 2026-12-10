import XCTest
@testable import Tembra

private actor CollectedSpeech {
    var segments: [TranscriptSegment] = []
    func receive(_ event: LocalSpeechEvent) {
        if case .segment(let segment) = event { segments.append(segment) }
    }
    func all() -> [TranscriptSegment] { segments }
}
final class AppleSpeechTests: XCTestCase {
    func testRealFrenchFileTranscription() async throws {
        let engine = AppleSpeechEngine()
        let availability = await engine.availability(for: .french)
        print("TEMBRA_SPEECH_AVAILABILITY: \(availability.detail)")
        guard availability.status != .unavailable else {
            throw XCTSkip("Moteur Apple indisponible sur ce simulateur : \(availability.detail)")
        }
        guard let speech = try await SyntheticFrenchSpeech.make() else {
            throw XCTSkip("Aucune voix française de synthèse sur cet appareil.")
        }
        defer { try? FileManager.default.removeItem(at: speech.url) }
        let resolved = await engine.locale(for: .french)
        let locale = try XCTUnwrap(resolved)
        let collected = CollectedSpeech()
        try await engine.transcribe(url: speech.url, locale: locale) { event in await collected.receive(event) }
        let segments = await collected.all()
        let text = segments.map(\.text).joined(separator: " ").lowercased()
        print("TEMBRA_SYNTHETIC_TRANSCRIPT: \(text)")
        XCTAssertTrue(text.contains("bonjour"), text)
        XCTAssertTrue(text.contains("réunion"), text)
        XCTAssertTrue(segments.allSatisfy { $0.start >= 0 && $0.end >= $0.start })
    }

    func testRealFluidAudioDiarization() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Le chargement Core ML de Community-1 est validé sur l’iPhone physique.")
#else
        guard let speech = try await SyntheticFrenchSpeech.make() else {
            throw XCTSkip("Aucune voix française de synthèse sur cet appareil.")
        }
        defer { try? FileManager.default.removeItem(at: speech.url) }
        let engine = FluidAudioDiarizationEngine()
        let turns = try await engine.diarize(url: speech.url) { event in
            print("TEMBRA_DIARIZATION_EVENT: \(event)")
        }
        print("TEMBRA_DIARIZATION_TURNS: \(turns)")
        XCTAssertFalse(turns.isEmpty)
        XCTAssertTrue(turns.allSatisfy {
            !$0.engineSpeakerID.isEmpty && $0.start >= 0 && $0.end > $0.start && $0.end <= speech.duration + 0.5
        })
#endif
    }

    func testStoredLongSessionDiarizationAndAlignment() async throws {
#if targetEnvironment(simulator)
        throw XCTSkip("Ce test utilise une séance réelle conservée sur l’iPhone.")
#else
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )
        let store = try SessionStore(root: base.appendingPathComponent("Sessions", isDirectory: true))
        let session = try XCTUnwrap(
            try store.list().sessions.first(where: { $0.duration >= 600 && $0.currentTranscript != nil }),
            "Aucune séance transcrite d’au moins dix minutes n’est disponible sur cet iPhone."
        )
        let transcript = try XCTUnwrap(session.currentTranscript)
        let turns = try await FluidAudioDiarizationEngine().diarize(url: store.audioURL(session)) { _ in }
        let engineIDs = turns.reduce(into: [String]()) { values, turn in
            if !values.contains(turn.engineSpeakerID) { values.append(turn.engineSpeakerID) }
        }
        let mapping = Dictionary(uniqueKeysWithValues: engineIDs.map { ($0, UUID()) })

        let attributed = SpeakerAttribution.apply(transcript, turns: turns, speakerIDs: mapping)

        XCTAssertFalse(turns.isEmpty)
        XCTAssertFalse(attributed.segments.isEmpty)
        XCTAssertEqual(
            attributed.segments.flatMap { $0.words ?? [] }.count,
            transcript.segments.flatMap { $0.words ?? [] }.count
        )
#endif
    }
}

private actor ImmediateBackupService: CloudBackupServing {
    func backup(_ sessions: [Session], localStore: SessionStore) async throws -> (BackupResult, Int, Int) {
        (BackupResult(copiedSessions: 0, unchangedSessions: sessions.count, copiedAudioBytes: 0), sessions.count, 0)
    }

    func pendingUploadCount() async throws -> Int {
        0
    }

    func prepareSync(localStore: SessionStore, excluding: Set<UUID>, busy: Set<UUID>, memory: SyncMemory) async throws -> (SyncPlan, SyncMemory, Int) {
        (SyncPlan(), memory, 0)
    }

    func deleteBackup(_ id: UUID) async throws -> Int { 0 }
}

private actor FlakyDeletionService: CloudBackupServing {
    private var failNextDeletion = true

    func backup(_ sessions: [Session], localStore: SessionStore) async throws -> (BackupResult, Int, Int) {
        (BackupResult(copiedSessions: 0, unchangedSessions: sessions.count, copiedAudioBytes: 0), 0, 0)
    }

    func pendingUploadCount() async throws -> Int { 0 }

    func prepareSync(localStore: SessionStore, excluding: Set<UUID>, busy: Set<UUID>, memory: SyncMemory) async throws -> (SyncPlan, SyncMemory, Int) {
        (SyncPlan(), memory, 0)
    }

    func deleteBackup(_ id: UUID) async throws -> Int {
        if failNextDeletion {
            failNextDeletion = false
            throw BackupError.iCloudUnavailable
        }
        return 0
    }
}

private actor DelayedUploadService: CloudBackupServing {
    private var checks = 0

    func backup(_ sessions: [Session], localStore: SessionStore) async throws -> (BackupResult, Int, Int) {
        (BackupResult(copiedSessions: 1, unchangedSessions: 0, copiedAudioBytes: 1024), 1, 1)
    }

    func pendingUploadCount() async throws -> Int {
        checks += 1
        return checks == 1 ? 1 : 0
    }

    func prepareSync(localStore: SessionStore, excluding: Set<UUID>, busy: Set<UUID>, memory: SyncMemory) async throws -> (SyncPlan, SyncMemory, Int) {
        (SyncPlan(), memory, 0)
    }

    func deleteBackup(_ id: UUID) async throws -> Int { 0 }
}

@MainActor final class CloudBackupStartupTests: XCTestCase {
    func testInitialCheckingStateStartsBackupAndFinishes() async throws {
        let suite = "ch.joey.tembra.backup-startup-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = CloudBackupController(service: ImmediateBackupService(), defaults: defaults)
        XCTAssertEqual(controller.phase, .checking)

        controller.start(capture: CaptureController.shared)
        for _ in 0..<100 where controller.phase != .ready {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(controller.phase, .ready)
        XCTAssertNotNil(controller.lastBackupAt)
        XCTAssertFalse(controller.hasPendingChanges)
    }

    func testBackupWaitsForICloudUploadBeforeReportingSuccess() async throws {
        let suite = "ch.joey.tembra.backup-upload-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = CloudBackupController(
            service: DelayedUploadService(),
            defaults: defaults,
            uploadCheckInterval: .milliseconds(100)
        )
        controller.start(capture: CaptureController.shared)

        for _ in 0..<100 where controller.phase != .pendingUpload {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.phase, .pendingUpload)
        XCTAssertNil(controller.lastBackupAt)
        XCTAssertTrue(controller.hasPendingChanges)

        for _ in 0..<100 where controller.phase != .ready {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(controller.phase, .ready)
        XCTAssertNotNil(controller.lastBackupAt)
        XCTAssertFalse(controller.hasPendingChanges)
    }

    func testCloudDeletionRequestSurvivesFailureAndRetry() async throws {
        #if targetEnvironment(simulator)
        let suite = "ch.joey.tembra.backup-delete-test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let capture = CaptureController.shared
        let store = try XCTUnwrap(capture.store)
        let session = Session(title: "Séance jetable de test")
        await capture.waitUntilLoaded()
        capture.upsert(try store.save(session), local: false)
        defer { try? store.delete(session.id); capture.remove(session.id, local: false) }

        let service = FlakyDeletionService()
        let firstController = CloudBackupController(service: service, defaults: defaults)
        try await firstController.deleteEverywhere(session, capture: capture)
        XCTAssertFalse(capture.sessions.contains { $0.id == session.id })
        XCTAssertEqual(firstController.pendingDeletionCount, 1)
        XCTAssertEqual(defaults.stringArray(forKey: "cloudPendingDeletionIDs"), [session.id.uuidString])

        let relaunchedController = CloudBackupController(service: service, defaults: defaults)
        XCTAssertEqual(relaunchedController.pendingDeletionCount, 1)
        await relaunchedController.retryPendingDeletions()
        XCTAssertEqual(relaunchedController.pendingDeletionCount, 0)
        XCTAssertEqual(defaults.stringArray(forKey: "cloudDeletedEverywhereIDs"), [session.id.uuidString])
        #else
        throw XCTSkip("Ce test crée une séance jetable uniquement dans le simulateur.")
        #endif
    }
}
