import Foundation
import Testing
@testable import TembraCore

struct SessionStoreTests {
    func temporaryStore() throws -> SessionStore {
        try SessionStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }
    @Test func roundTripAndSearch() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        var session = Session(title: "Réunion Éléonore")
        session.state = .saved
        session.transcripts = [Transcript(segments: [TranscriptSegment(start: 0, end: 2, text: "Le devis est accepté.")])]
        let saved = try store.save(session)
        let loaded = try store.load(session.id)
        #expect(loaded == saved)
        #expect(saved.updatedAt != nil)
        #expect(loaded.matches("reunion eleonore"))
        #expect(loaded.matches("ACCEPTE"))
        #expect(!loaded.matches("facture"))
    }
    @Test func legacyLibraryMovesWithoutTouchingForeignFilesOrOverwriting() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: base) }
        let legacyRoot = base.appendingPathComponent("Sessions")
        let legacy = try SessionStore(root: legacyRoot)
        var first = Session(title: "Ancienne séance"); first.state = .saved
        var clash = Session(title: "Ancienne copie"); clash.state = .saved
        try legacy.save(first); try legacy.save(clash)
        try fm.createDirectory(at: legacyRoot.appendingPathComponent("Cache-autre-app"), withIntermediateDirectories: true)
        try fm.createDirectory(at: legacyRoot.appendingPathComponent(UUID().uuidString), withIntermediateDirectories: true)

        let destination = base.appendingPathComponent("Tembra/Sessions")
        let current = try SessionStore(root: destination)
        clash.title = "Copie récente"
        try current.save(clash)

        #expect(try SessionStore.migrateLegacyLibrary(from: legacyRoot, to: destination) == 1)
        #expect(try current.load(first.id).title == "Ancienne séance")
        #expect(try current.load(clash.id).title == "Copie récente")
        #expect(fm.fileExists(atPath: legacyRoot.appendingPathComponent("Cache-autre-app").path))
        #expect(fm.fileExists(atPath: legacy.directory(clash.id).path))
        #expect(try SessionStore.migrateLegacyLibrary(from: legacyRoot, to: destination) == 0)

        let emptyLegacy = base.appendingPathComponent("Vide")
        let onlyOne = try SessionStore(root: emptyLegacy)
        var lone = Session(); lone.state = .saved
        try onlyOne.save(lone)
        #expect(try SessionStore.migrateLegacyLibrary(from: emptyLegacy, to: destination) == 1)
        #expect(!fm.fileExists(atPath: emptyLegacy.path))
    }
    @Test func corruptedSessionDoesNotEraseOthers() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        let good = Session(); let broken = Session()
        try store.save(good); try store.save(broken)
        try Data("broken".utf8).write(to: store.directory(broken.id).appendingPathComponent("session.json"))
        let result = try store.list()
        #expect(result.sessions.map(\.id) == [good.id]); #expect(result.unreadable == 1)
        #expect(FileManager.default.fileExists(atPath: store.directory(broken.id).path))
    }
    @Test func missingAudioCannotBeSealed() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        let session = Session(); try store.save(session)
        #expect(throws: (any Error).self) { try store.seal(session, duration: 10) }
        #expect(try store.load(session.id).state == .recording)
    }
    @Test func sealStoresIntegrityAndDeletionRemovesOnlySelectedSession() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        var first = Session(); let second = Session()
        try store.save(first); try store.save(second)
        try Data(repeating: 42, count: 2048).write(to: store.audioURL(first))
        first.state = .saved
        let sealed = try store.seal(first, duration: 60)
        #expect(sealed.audioBytes == 2048)
        #expect(sealed.audioSHA256 == (try SessionStore.digest(store.audioURL(first))))
        try store.delete(first.id)
        #expect(try store.list().sessions.map(\.id) == [second.id])
    }
    @Test func unsupportedVersionIsPreserved() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        var session = Session(); try store.save(session); session.schemaVersion = 2
        try JSONEncoder().encode(session).write(to: store.directory(session.id).appendingPathComponent("session.json"))
        #expect(throws: StoreError.self) { try store.load(session.id) }
        #expect(try store.list().unreadable == 1)
    }
    @Test func exportKeepsAccentsAndDoesNotGuessSpeaker() {
        var session = Session(title: "Essai")
        session.transcripts = [Transcript(segments: [.init(start: 65, end: 67, text: "Échéance à confirmer.")])]
        let text = TextExport.transcript(session)
        #expect(text.contains("[00:01:05] Voix non attribuée"))
        #expect(text.contains("Échéance à confirmer."))
    }
    @Test func analysisRejectsFabricatedReferencesAndAcceptsEmptyActions() throws {
        let transcript = Transcript(segments: [.init(start: 0, end: 3, text: "Bonjour.")])
        var result = Analysis(id: UUID(), transcriptID: transcript.id, overview: "Salutations", topics: [], decisions: [], questions: [], actions: [], createdAt: Date(), provider: "test")
        try result.validate(against: transcript, speakers: [])
        result.actions = [Finding(id: UUID(), text: "Envoyer un devis", sourceIDs: [UUID()], ownerID: nil, dueText: nil)]
        #expect(throws: StoreError.self) { try result.validate(against: transcript, speakers: []) }
    }
    @Test func analysisExportKeepsSourcesAndDoesNotInventOwners() {
        let segment = TranscriptSegment(start: 65, end: 68, text: "On valide le devis.")
        let transcript = Transcript(segments: [segment])
        var session = Session(title: "Rendez-vous client")
        session.transcripts = [transcript]
        session.analyses = [Analysis(id: UUID(), transcriptID: transcript.id, overview: "Le devis est validé.", topics: [], decisions: [Finding(id: UUID(), text: "Valider le devis", sourceIDs: [segment.id], ownerID: nil, dueText: nil)], questions: [], actions: [], createdAt: Date(), provider: "test")]
        let export = TextExport.analysis(session)
        #expect(export?.contains("00:01:05") == true)
        #expect(export?.contains("Responsable :") == false)
        #expect(export?.contains("Échéance :") == false)
        #expect(export?.contains("Aucun élément relevé.") == true)
    }
    @Test func correctionKeepsPreviousVersionAndMarksAnalysisStale() {
        var session = Session()
        let first = Transcript(segments: [.init(start: 0, end: 1, text: "Texte initial")])
        session.transcripts = [first]
        session.analyses = [Analysis(id: UUID(), transcriptID: first.id, overview: "Résumé", topics: [], decisions: [], questions: [], actions: [], createdAt: Date(), provider: "test")]
        #expect(!session.analysisNeedsReview)
        session.transcripts.append(Transcript(segments: [.init(start: 0, end: 1, text: "Texte corrigé")]))
        #expect(session.analysisNeedsReview); #expect(session.transcripts.first == first)
    }
    @Test func withdrawnWritingToolsDraftRemainsReadable() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        var session = Session()
        let original = Transcript(segments: [.init(start: 0, end: 1, text: "Bonjour")])
        session.transcripts = [original]
        session.writingToolsDrafts = [WritingToolsDraft(transcriptID: original.id, text: "Premier brouillon")]
        try store.save(session)
        #expect(try store.load(session.id).writingToolsDrafts?.first?.text == "Premier brouillon")
    }
    @Test func largeLibrary() throws {
        let store = try temporaryStore(); defer { try? FileManager.default.removeItem(at: store.root) }
        for index in 0..<500 { try store.save(Session(createdAt: Date(timeIntervalSince1970: Double(index)), title: "Séance \(index)")) }
        let result = try store.list()
        #expect(result.sessions.count == 500); #expect(result.unreadable == 0)
        #expect(result.sessions.first?.title == "Séance 499")
    }
}

struct CloudBackupStoreTests {
    private func roots() throws -> (source: SessionStore, backup: CloudBackupStore, restored: SessionStore, base: URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return (
            try SessionStore(root: base.appendingPathComponent("source")),
            try CloudBackupStore(root: base.appendingPathComponent("icloud")),
            try SessionStore(root: base.appendingPathComponent("restored")),
            base
        )
    }

    @Test func versionedBackupRestoresLatestSessionWithoutDuplicatingAudio() throws {
        let fixture = try roots(); defer { try? FileManager.default.removeItem(at: fixture.base) }
        var session = Session(title: "Premier titre")
        try fixture.source.save(session)
        try Data(repeating: 37, count: 4096).write(to: fixture.source.audioURL(session))
        session.state = .saved
        session = try fixture.source.seal(session, duration: 42)

        let first = try fixture.backup.backup([session], from: fixture.source, now: Date(timeIntervalSince1970: 100))
        #expect(first.copiedSessions == 1)
        #expect(first.copiedAudioBytes == 4096)

        session.title = "Titre corrigé"
        try fixture.source.save(session)
        let second = try fixture.backup.backup([session], from: fixture.source, now: Date(timeIntervalSince1970: 200))
        #expect(second.copiedSessions == 1)
        #expect(second.copiedAudioBytes == 0)

        let sessionRoot = fixture.backup.root.appendingPathComponent(session.id.uuidString)
        let audioFiles = try FileManager.default.contentsOfDirectory(at: sessionRoot.appendingPathComponent("audio"), includingPropertiesForKeys: nil)
        let versions = try FileManager.default.contentsOfDirectory(at: sessionRoot.appendingPathComponent("versions"), includingPropertiesForKeys: nil)
        #expect(audioFiles.count == 1)
        #expect(versions.count == 2)

        let restored = try fixture.backup.restoreMissing(into: fixture.restored)
        #expect(restored.restoredSessions == 1)
        #expect(try fixture.restored.load(session.id).title == "Titre corrigé")
        #expect(try SessionStore.digest(fixture.restored.audioURL(session)) == session.audioSHA256)

        let duplicateAttempt = try fixture.backup.restoreMissing(into: fixture.restored)
        #expect(duplicateAttempt.restoredSessions == 0)
        #expect(duplicateAttempt.existingSessions == 1)
        #expect(try fixture.restored.list().sessions.count == 1)
    }

    @Test func corruptedCloudAudioNeverReplacesLocalData() throws {
        let fixture = try roots(); defer { try? FileManager.default.removeItem(at: fixture.base) }
        var session = Session(title: "Intégrité")
        try fixture.source.save(session)
        try Data(repeating: 12, count: 1024).write(to: fixture.source.audioURL(session))
        session.state = .saved
        session = try fixture.source.seal(session, duration: 10)
        _ = try fixture.backup.backup([session], from: fixture.source)

        let audioDirectory = fixture.backup.root.appendingPathComponent(session.id.uuidString).appendingPathComponent("audio")
        let remoteAudio = try #require(FileManager.default.contentsOfDirectory(at: audioDirectory, includingPropertiesForKeys: nil).first)
        try Data("corrompu".utf8).write(to: remoteAudio)

        #expect(throws: BackupError.audioIntegrity) {
            try fixture.backup.restoreMissing(into: fixture.restored)
        }
        #expect(try fixture.restored.list().sessions.isEmpty)
    }

    @Test func deletionRemovesOnlySelectedCloudCopyAndPreventsRestore() throws {
        let fixture = try roots(); defer { try? FileManager.default.removeItem(at: fixture.base) }
        var first = Session(title: "À effacer")
        var second = Session(title: "À conserver")
        for session in [first, second] {
            try fixture.source.save(session)
            try Data(repeating: 14, count: 512).write(to: fixture.source.audioURL(session))
        }
        first.state = .saved; second.state = .saved
        first = try fixture.source.seal(first, duration: 5)
        second = try fixture.source.seal(second, duration: 5)
        _ = try fixture.backup.backup([first, second], from: fixture.source)

        let result = try fixture.backup.restoreMissing(into: fixture.restored, excluding: [first.id])
        #expect(result.restoredSessions == 1)
        #expect(try fixture.restored.list().sessions.map(\.id) == [second.id])

        #expect(try fixture.backup.deleteBackup(first.id))
        #expect(!(try fixture.backup.deleteBackup(first.id)))
        #expect(try fixture.backup.backupCount() == 1)
        #expect(try fixture.backup.restoreMissing(into: fixture.restored).restoredSessions == 0)
        #expect(try fixture.restored.load(second.id).title == "À conserver")
    }
}
