import Foundation

/// UI automation uses its own storage and preferences, never the user's library.
/// The override is absent from release builds.
enum AppEnvironment {
    static var testRunID: String? {
        #if DEBUG
        ProcessInfo.processInfo.environment["TEMBRA_TEST_RUN"].flatMap(UUID.init(uuidString:))?.uuidString
        #else
        nil
        #endif
    }
    static var sessionDirectory: String { testRunID.map { "UITestSessions/\($0)" } ?? "Sessions" }
    static var defaults: UserDefaults {
        testRunID.flatMap { UserDefaults(suiteName: "ch.joey.tembra.uitests.\($0)") } ?? .standard
    }
    /// Stable identifier of this installation, recorded in synchronised revisions and jobs.
    static let deviceID: String = {
        if let known = defaults.string(forKey: "syncDeviceID") { return known }
        let created = "\(DeviceLabel.family)-\(UUID().uuidString)"
        defaults.set(created, forKey: "syncDeviceID")
        return created
    }()
    /// A job started on another device keeps running there; it is only considered stale here
    /// once no device could plausibly still be processing it.
    static func ownsOrAbandoned(deviceID: String?, startedAt: Date) -> Bool {
        deviceID == nil || deviceID == self.deviceID || startedAt < Date().addingTimeInterval(-6 * 3600)
    }
    /// Call once the library has been read (`waitUntilLoaded`).
    @MainActor static func seedTranscriptFixture(capture: CaptureController) {
        #if DEBUG
        guard testRunID != nil, ProcessInfo.processInfo.environment["TEMBRA_TRANSCRIPT_FIXTURE"] == "1",
              let store = capture.store else { return }
        do {
            guard capture.loaded, capture.sessions.isEmpty else { return }
            var session = Session(title: "Essai fictif — relecture")
            session.state = .saved; session.duration = 10
            session.note = "Données fictives pour tester la relecture. Aucun résultat de reconnaissance vocale."
            session.transcripts = [Transcript(segments: [.init(start: 1, end: 4, text: "Le rendez-vous est lundi.")], origin: "Texte fictif de test")]
            capture.upsert(try store.save(session))
        } catch { capture.errorMessage = error.localizedDescription }
        #endif
    }
}
