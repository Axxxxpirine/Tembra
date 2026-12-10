import AVFoundation
import Observation
#if os(iOS)
@preconcurrency import ActivityKit
import UIKit
#endif

@MainActor @Observable
final class CaptureController: NSObject {
    static let shared = CaptureController()
    /// The library, newest first. Read once at launch, then kept up to date one session at a
    /// time (`upsert`, `remove`): it is the copy every screen and controller works on.
    private(set) var sessions: [Session] = []
    /// False until the library has been read once; the lists show progress rather than "empty".
    private(set) var loaded = false
    /// Counts the changes made on this device. iCloud uploads follow this number instead of
    /// comparing whole libraries, and sessions merely received from iCloud never raise it.
    private(set) var localChangeCounter = 0
    /// Sessions an automatic sequence (the Mac's « Analyser ») is working on: they cannot be
    /// deleted, transcribed or diarized by hand meanwhile.
    private(set) var reservedIDs: Set<UUID> = []
    private(set) var current: Session?
    private(set) var elapsed: Double = 0
    private(set) var busy = false
    var errorMessage: String?
    private(set) var libraryWarning: String?
    private(set) var store: SessionStore?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var timer: Timer?
    #if os(iOS)
    @ObservationIgnored private var activity: Activity<CaptureActivity>?
    #else
    /// Keeps the Mac awake while the microphone is recording, even with the lid display asleep.
    @ObservationIgnored private var wakeActivity: NSObjectProtocol?
    #endif
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var audioOwner = UUID()
    @ObservationIgnored private var lastCommand = Date.distantPast
    @ObservationIgnored private var initialLoad: Task<Void, Never>?
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private let launchedAt = Date()

    override private init() {
        super.init()
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            #if os(macOS)
            // Not sandboxed: Application Support is shared by every app, so the library lives in
            // Tembra's own private folder. Version 1.0.0 used the shared root; its sessions move here.
            let folder = base.appendingPathComponent("Tembra", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            let root = folder.appendingPathComponent(AppEnvironment.sessionDirectory, isDirectory: true)
            if AppEnvironment.testRunID == nil {
                do { try SessionStore.migrateLegacyLibrary(from: base.appendingPathComponent("Sessions", isDirectory: true), to: root) }
                catch { errorMessage = String(localized: "Certaines séances de l’ancien dossier n’ont pas pu être déplacées : \(error.localizedDescription)") }
            }
            store = try SessionStore(root: root)
            #else
            store = try SessionStore(root: base.appendingPathComponent(AppEnvironment.sessionDirectory, isDirectory: true))
            #endif
        } catch { errorMessage = error.localizedDescription }
        #if os(iOS)
        // A terminated app must not leave an old recording indicator behind.
        let previousActivities = Activity<CaptureActivity>.activities
        Task { for old in previousActivities { await old.end(nil, dismissalPolicy: .immediate) } }
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in await self?.finish(interrupted: true) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in await self?.finish(interrupted: true) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.finish(interrupted: true) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setBackground(true) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.setBackground(false) }
        })
        #endif
        initialLoad = Task { [weak self] in await self?.loadLibrary() }
    }

    // MARK: Library

    /// One pass over the library, off the main thread: reads every record once, closes what a
    /// previous run left unfinished (capture, transcription, detection of voices) and applies
    /// the at-rest file protection.
    private func loadLibrary() async {
        defer { loaded = true }
        guard let store else { return }
        #if os(iOS)
        // Launched under the lock screen (a control, a Live Activity button): records at rest
        // cannot be read until the iPhone is unlocked. Wait instead of reporting them unreadable.
        while !UIApplication.shared.isProtectedDataAvailable {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
        #endif
        let launchedAt = launchedAt
        let outcome = await Task.detached(priority: .userInitiated) {
            LibraryRecovery.run(store: store, launchedAt: launchedAt)
        }.value
        // A capture started while the library was being read is already published here.
        let known = Set(sessions.map(\.id))
        sessions = (sessions + outcome.sessions.filter { !known.contains($0.id) }).sorted { $0.createdAt > $1.createdAt }
        libraryWarning = outcome.unreadable > 0 ? String(localized: "\(outcome.unreadable) séances illisibles. Les fichiers ont été conservés.") : nil
        if let error = outcome.error { errorMessage = error }
    }

    /// Returns once the library has been read. Capture never waits for it.
    func waitUntilLoaded() async { await initialLoad?.value }

    /// Publishes one session without reading the library again. `local` tells whether the
    /// change was made on this device and must therefore reach iCloud.
    func upsert(_ session: Session, local: Bool = true) {
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: sessions.firstIndex { $0.createdAt < session.createdAt } ?? sessions.endIndex)
        }
        if local { localChangeCounter &+= 1 }
    }

    func remove(_ id: UUID, local: Bool = true) {
        sessions.removeAll { $0.id == id }
        if local { localChangeCounter &+= 1 }
    }

    /// Reads these sessions again after something else wrote them (an iCloud pass).
    func refresh(_ ids: [UUID]) {
        guard let store else { return }
        for id in ids {
            if let session = try? store.load(id) { upsert(session, local: false) }
            else if !FileManager.default.fileExists(atPath: store.directory(id).path) { remove(id, local: false) }
        }
    }

    /// The session as last published, else as stored.
    func session(_ id: UUID) throws -> Session {
        if let known = sessions.first(where: { $0.id == id }) { return known }
        guard let store else { throw CaptureError.storage }
        return try store.load(id)
    }

    /// Applies one change to the latest copy of a session, then publishes only that session.
    /// With `persist: false` the change stays in memory until `persist(_:)`: the steady progress
    /// of a long job is not worth rewriting a large record on the main thread every time.
    @discardableResult
    func update(_ id: UUID, local: Bool = true, persist: Bool = true, _ change: (inout Session) throws -> Void) throws -> Session {
        guard let store else { throw CaptureError.storage }
        var session = try session(id)
        try change(&session)
        if persist { session = try store.save(session) }
        upsert(session, local: local)
        return session
    }

    /// Writes the published copy of a session that was updated with `persist: false`.
    func persist(_ id: UUID, local: Bool = false) throws {
        guard let store, let session = sessions.first(where: { $0.id == id }) else { return }
        upsert(try store.save(session), local: local)
    }

    func reserve(_ id: UUID) { reservedIDs.insert(id) }
    func release(_ id: UUID) { reservedIDs.remove(id) }

    // MARK: Capture

    func toggle() async throws {
        guard !busy, Date().timeIntervalSince(lastCommand) > 0.65 else { return }
        lastCommand = Date()
        if current != nil { await finish(); return }
        try await start()
    }
    func start() async throws {
        guard !busy, current == nil else { return }
        guard let store else { throw CaptureError.storage }
        busy = true; defer { endBusy() }
        guard await AVAudioApplication.requestRecordPermission() else { throw CaptureError.permission }
        #if os(iOS)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { throw CaptureError.activities }
        #endif
        let capacity = try store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard capacity > 150_000_000 else { throw CaptureError.space }
        var session = Session()
        session.recordedOn = DeviceLabel.family
        session = try store.save(session) // The journal exists before the first audio byte.
        do {
            #if os(iOS)
            // Establish the visible recording activity before activating the microphone.
            activity = try Activity.request(attributes: CaptureActivity(captureID: session.id), content: ActivityContent(state: .init(startedAt: Date(), paused: false), staleDate: nil), pushType: nil)
            #else
            wakeActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Enregistrement Tembra en cours")
            #endif
            audioOwner = UUID()
            try await AudioSessionCoordinator.shared.activate(for: audioOwner, purpose: .recording)
            // CAF/PCM supports progressive writes, avoids a compressed-container footer dependency.
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24000.0, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
            let engine = try AVAudioRecorder(url: store.audioURL(session), settings: settings)
            engine.delegate = self
            guard engine.prepareToRecord() else { throw CaptureError.start }
            guard engine.record(), engine.isRecording else { throw CaptureError.start }
            recorder = engine; current = session; elapsed = 0
            scheduleTimer()
            upsert(session)
        } catch {
            recorder?.stop(); recorder = nil
            let audioURL = store.audioURL(session)
            let frames = (try? AVAudioFile(forReading: audioURL).length) ?? 0
            if frames > 0 {
                session.state = .failed; session.note = error.localizedDescription
                if let saved = try? store.save(session) { upsert(saved) }
            } else {
                // A control attempt that never reached the microphone isn't a
                // recording and must not appear as an empty failed session.
                try? store.delete(session.id)
                remove(session.id, local: false)
            }
            await endIndicator()
            await AudioSessionCoordinator.shared.deactivate(for: audioOwner)
            throw error
        }
    }

    /// The display shows whole seconds, and nothing shows them in the background: the timer
    /// then only checks, at a slow pace, that the recorder is still alive.
    private func scheduleTimer() {
        timer?.invalidate(); timer = nil
        guard recorder != nil, current != nil else { return }
        let interval = inBackground ? 2.0 : 0.25
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        next.tolerance = interval / 4
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }
    private func setBackground(_ value: Bool) {
        guard inBackground != value else { return }
        inBackground = value
        guard current != nil else { return }
        scheduleTimer()
        if !value { tick() }
    }
    private func tick() {
        guard let recorder, let session = current else { return }
        if recorder.isRecording {
            let now = recorder.currentTime
            if !inBackground, Int(now) != Int(elapsed) { elapsed = now }
        } else if session.state == .recording {
            Task { await finish(interrupted: true) }
        }
    }
    func pauseOrResume() async {
        guard !busy, var session = current, let recorder, let store else { return }
        busy = true; defer { endBusy() }
        if recorder.isRecording { recorder.pause(); session.state = .paused }
        else {
            guard recorder.record() else { errorMessage = CaptureError.start.localizedDescription; return }
            session.state = .recording
        }
        elapsed = recorder.currentTime
        session.duration = elapsed
        do { session = try store.save(session) } catch { errorMessage = error.localizedDescription }
        current = session
        upsert(session, local: false)
        #if os(iOS)
        await activity?.update(ActivityContent(state: .init(startedAt: Date().addingTimeInterval(-elapsed), paused: session.state == .paused), staleDate: nil))
        #endif
    }

    /// Ends the capture in progress. A request that arrives while another command is still
    /// running (an interruption during a pause, ⌘Q while starting) waits for it instead of being
    /// dropped; it then finalises whatever capture is left, or nothing.
    func finish(interrupted: Bool = false) async {
        while busy { await idle() }
        guard var session = current, let store else { return }
        busy = true; defer { endBusy() }
        #if os(iOS)
        let background = UIApplication.shared.beginBackgroundTask(withName: "Finaliser la séance")
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
        #endif
        timer?.invalidate(); timer = nil
        recorder?.stop(); recorder = nil
        session.state = interrupted ? .interrupted : .saved
        session.note = interrupted ? String(localized: "Une interruption a arrêté la capture. Vérifiez la fin de l’audio avant de poursuivre.") : nil
        do {
            // Reading the whole audio back for its hash takes a moment on a long session:
            // done off the main thread, while `busy` keeps other commands waiting.
            let closing = session
            session = try await Task.detached(priority: .userInitiated) {
                let file = try AVAudioFile(forReading: store.audioURL(closing))
                return try store.seal(closing, duration: Double(file.length) / file.processingFormat.sampleRate)
            }.value
        } catch {
            session.state = .failed; session.note = error.localizedDescription
            errorMessage = String(localized: "Finalisation à vérifier : \(error.localizedDescription)")
            if let saved = try? store.save(session) { session = saved }
        }
        current = nil; elapsed = 0
        upsert(session)
        await endIndicator()
        await AudioSessionCoordinator.shared.deactivate(for: audioOwner)
    }

    private func idle() async { await withCheckedContinuation { idleWaiters.append($0) } }
    private func endBusy() {
        busy = false
        let waiting = idleWaiters; idleWaiters = []
        for waiter in waiting { waiter.resume() }
    }
    private func endIndicator() async {
        #if os(iOS)
        await activity?.end(nil, dismissalPolicy: .immediate); activity = nil
        #else
        if let wakeActivity { ProcessInfo.processInfo.endActivity(wakeActivity) }
        wakeActivity = nil
        #endif
    }
    func rename(_ session: Session, title: String) throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try update(session.id) { $0.title = clean; $0.markEdited("title") }
    }
    func delete(_ session: Session) throws {
        guard session.id != current?.id else { throw CaptureError.active }
        guard !reservedIDs.contains(session.id) else { throw CaptureError.processing }
        try store?.delete(session.id); remove(session.id)
    }
}
extension CaptureController: AVAudioRecorderDelegate {
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: (any Error)?) {
        Task { @MainActor [weak self] in await self?.finish(interrupted: true) }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        guard !flag else { return }
        Task { @MainActor [weak self] in await self?.finish(interrupted: true) }
    }
}

/// What the launch pass does to the stored library, away from the main thread.
enum LibraryRecovery {
    struct Outcome: Sendable {
        var sessions: [Session] = []
        var unreadable = 0
        var error: String?
    }

    /// Sessions created after `launchedAt` belong to this run (a capture started while the
    /// library was still being read) and are left alone.
    static func run(store: SessionStore, launchedAt: Date) -> Outcome {
        var outcome = Outcome()
        let stored: [Session]
        do { (stored, outcome.unreadable) = try store.list() }
        catch { outcome.error = error.localizedDescription; return outcome }
        for var session in stored {
            guard session.createdAt < launchedAt else { outcome.sessions.append(session); continue }
            do {
                if session.state == .failed, session.duration == 0, session.audioBytes == 0,
                   ((try? AVAudioFile(forReading: store.audioURL(session)).length) ?? 0) == 0 {
                    try store.delete(session.id)
                    continue
                }
                var changed = false
                if session.state == .recording || session.state == .paused {
                    session.state = .interrupted
                    session.note = String(localized: "La capture s’est arrêtée sans finalisation. Vérifiez l’audio récupéré.")
                    do {
                        let file = try AVAudioFile(forReading: store.audioURL(session))
                        session = try store.seal(session, duration: Double(file.length) / file.processingFormat.sampleRate)
                    } catch {
                        session.note = String(localized: "Audio à vérifier après interruption. Aucune portion non écrite ne peut être garantie.")
                        changed = true
                    }
                }
                // A job started on another device is still running there; only ours can be stale.
                if let job = session.latestTranscriptionJob, job.stage.isActive, AppEnvironment.ownsOrAbandoned(deviceID: job.deviceID, startedAt: job.startedAt),
                   (try? session.updateTranscription(jobID: job.id, stage: .interrupted,
                        message: String(localized: "Le traitement s’est arrêté. Les passages déjà obtenus sont conservés. Vous pouvez relancer la transcription."))) != nil {
                    changed = true
                }
                if let job = session.latestDiarizationJob, job.stage.isActive, AppEnvironment.ownsOrAbandoned(deviceID: job.deviceID, startedAt: job.startedAt),
                   (try? session.updateDiarization(jobID: job.id, stage: .interrupted,
                        message: String(localized: "Le traitement s’est arrêté. L’audio et la transcription sont conservés ; vous pouvez relancer la détection."))) != nil {
                    changed = true
                }
                if changed { session = try store.save(session) }
                // Also upgrades the libraries written before the stricter protection class.
                store.protectAtRest(session.id)
            } catch {
                if outcome.error == nil { outcome.error = error.localizedDescription }
            }
            outcome.sessions.append(session)
        }
        return outcome
    }
}

enum CaptureError: LocalizedError {
    case permission, space, start, storage, activities, active, processing
    var errorDescription: String? {
        switch self {
        #if os(macOS)
        case .permission: String(localized: "Le microphone est désactivé. Autorisez Tembra dans Réglages Système > Confidentialité et sécurité > Microphone.")
        #else
        case .permission: String(localized: "Le microphone est désactivé. Autorisez Tembra dans Réglages > Confidentialité et sécurité > Microphone.")
        #endif
        case .space: String(localized: "L’espace disponible est insuffisant pour démarrer sereinement. Libérez au moins 150 Mo puis réessayez.")
        case .start: String(localized: "Le microphone n’a pas démarré. Vérifiez qu’aucune autre app ne l’utilise, puis réessayez.")
        case .storage: String(localized: "Le stockage local est indisponible. Relancez Tembra avant de réessayer.")
        case .activities: String(localized: "Activez les activités en direct pour Tembra dans Réglages afin de garder un indicateur de capture visible.")
        case .active: String(localized: "Terminez l’enregistrement avant de supprimer cette séance.")
        case .processing: String(localized: "Attendez la fin de l’analyse en cours avant de supprimer cette séance.")
        }
    }
}
