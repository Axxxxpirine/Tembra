import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

enum CloudBackupPhase: Equatable {
    case disabled
    case checking
    case backingUp
    case pendingUpload
    case restoring
    case syncing
    case ready
    case unavailable
    case failed

    var label: String {
        switch self {
        case .disabled: String(localized: "Désactivée", comment: "iCloud backup state (feminine: la sauvegarde)")
        case .checking: String(localized: "Vérification…")
        case .backingUp: String(localized: "Sauvegarde…")
        case .pendingUpload: String(localized: "Envoi iCloud en attente")
        case .restoring: String(localized: "Restauration…")
        case .syncing: String(localized: "Synchronisation…")
        case .ready: String(localized: "À jour", comment: "iCloud backup state")
        case .unavailable: String(localized: "iCloud indisponible")
        case .failed: String(localized: "À vérifier", comment: "iCloud backup state")
        }
    }

    var isBusy: Bool { self == .checking || isProcessing }
    var isProcessing: Bool { self == .backingUp || self == .restoring || self == .syncing }
}

protocol CloudBackupServing: Sendable {
    func backup(_ sessions: [Session], localStore: SessionStore) async throws -> (BackupResult, Int, Int)
    func pendingUploadCount() async throws -> Int
    /// Downloads records and installs new sessions; local merges are returned for the caller.
    func prepareSync(localStore: SessionStore, excluding: Set<UUID>, busy: Set<UUID>, memory: SyncMemory) async throws -> (SyncPlan, SyncMemory, Int)
    func deleteBackup(_ id: UUID) async throws -> Int
    /// Whether iCloud holds this exact version of the session with its audio.
    func contains(_ session: Session) async -> Bool
}

extension CloudBackupServing {
    /// Services that cannot tell never promise a recoverable copy.
    func contains(_ session: Session) async -> Bool { false }
}

actor ICloudBackupService: CloudBackupServing {
    private let containerIdentifier = "iCloud.ch.joey.tembra"
    private let deviceID: String

    init(deviceID: String = AppEnvironment.deviceID) {
        self.deviceID = deviceID
    }

    func backup(_ sessions: [Session], localStore: SessionStore) throws -> (BackupResult, Int, Int) {
        let store = try backupStore()
        let result = try store.backup(sessions, from: localStore, deviceID: deviceID)
        return (result, try store.backupCount(), try pendingUploadCount(in: store.root))
    }

    func pendingUploadCount() throws -> Int {
        let store = try backupStore()
        return try pendingUploadCount(in: store.root)
    }

    func prepareSync(localStore: SessionStore, excluding: Set<UUID>, busy: Set<UUID>, memory: SyncMemory) async throws -> (SyncPlan, SyncMemory, Int) {
        let store = try backupStore()
        try await downloadRecords(in: store.root)
        var memory = memory
        let plan = try store.prepareSync(into: localStore, excluding: excluding, busy: busy, memory: &memory) { url in
            // Audio stays in iCloud until a session is actually missing here, then downloads
            // in the background; the session is installed on a later pass once complete.
            let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if status == .current || (status == nil && FileManager.default.isReadableFile(atPath: url.path)) { return true }
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return false
        }
        return (plan, memory, try store.backupCount())
    }

    func deleteBackup(_ id: UUID) throws -> Int {
        let store = try backupStore()
        try store.deleteBackup(id)
        return try store.backupCount()
    }

    func contains(_ session: Session) -> Bool {
        (try? backupStore())?.contains(session) ?? false
    }

    private func backupStore() throws -> CloudBackupStore {
        guard FileManager.default.ubiquityIdentityToken != nil,
              let container = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier) else {
            throw BackupError.iCloudUnavailable
        }
        let root = container
            .appendingPathComponent("Documents", isDirectory: true)
            .appendingPathComponent("TembraBackups", isDirectory: true)
            .appendingPathComponent("v\(CloudBackupStore.formatVersion)", isDirectory: true)
        return try CloudBackupStore(root: root)
    }

    /// Session records and deletion markers are small: fetch every one of them, briefly.
    /// Records still in transit are simply picked up by the next pass.
    private func downloadRecords(in root: URL) async throws {
        var pending = recordsToDownload(in: root)
        for url in pending { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        for _ in 0..<40 where !pending.isEmpty {
            try Task.checkCancellation()
            pending.removeAll { url in
                (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) == .current
            }
            if !pending.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        }
    }

    private func recordsToDownload(in root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        ) else { return [] }
        var pending: [URL] = []
        for case let url as URL in enumerator {
            let parent = url.deletingLastPathComponent()
            guard parent.lastPathComponent != "audio" else { continue }
            let name = url.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                // Placeholder for a file not downloaded yet: request the real file.
                pending.append(parent.appendingPathComponent(String(name.dropFirst().dropLast(7))))
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            guard values?.isRegularFile == true, values?.isUbiquitousItem == true,
                  values?.ubiquitousItemDownloadingStatus != .current else { continue }
            pending.append(url)
        }
        return pending
    }

    private func pendingUploadCount(in root: URL) throws -> Int {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var pending = 0
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey
            ])
            guard values.isRegularFile == true else { continue }
            if let error = values.ubiquitousItemUploadingError { throw error }
            if values.ubiquitousItemIsUploaded != true { pending += 1 }
        }
        return pending
    }
}

@MainActor @Observable
final class CloudBackupController {
    private(set) var enabled: Bool
    private(set) var phase: CloudBackupPhase
    private(set) var lastBackupAt: Date?
    private(set) var lastSyncAt: Date?
    private(set) var backupCount = 0
    private(set) var hasPendingChanges = false
    private(set) var message: String?
    private(set) var syncMessage: String?
    private(set) var waitingForAudio = 0
    private(set) var pendingDeletionCount = 0
    private(set) var deletionMessage: String?
    private(set) var deletingBackups = false
    @ObservationIgnored private let service: any CloudBackupServing
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var scheduledTask: Task<Void, Never>?
    @ObservationIgnored private var uploadVerificationTask: Task<Void, Never>?
    @ObservationIgnored private var periodicTask: Task<Void, Never>?
    @ObservationIgnored private var changeGeneration = 0
    /// A change made while another iCloud pass runs is backed up right after it.
    @ObservationIgnored private var backupDeferred = false
    @ObservationIgnored private let uploadCheckInterval: Duration
    @ObservationIgnored private var deletedEverywhereIDs: Set<UUID>
    @ObservationIgnored private var pendingDeletionIDs: Set<UUID>
    /// Removed from this device only: never reinstalled automatically, still restorable by hand.
    @ObservationIgnored private var locallyRemovedIDs: Set<UUID>
    @ObservationIgnored private var busyIDs: @MainActor () -> Set<UUID> = { [] }
    @ObservationIgnored private var syncMemory = SyncMemory()
    /// Raised when synchronisation is turned off: a pass still running then reports nothing.
    @ObservationIgnored private var runGeneration = 0
    @ObservationIgnored private var cancelWork: (() -> Void)?
    /// Sessions handed to the last backup pass, and where they live: once iCloud confirms the
    /// upload they leave the device backup, which would otherwise store the same audio again.
    @ObservationIgnored private var uploadedIDs: [UUID] = []
    @ObservationIgnored private var uploadedStore: SessionStore?

    init(
        service: any CloudBackupServing = ICloudBackupService(),
        defaults: UserDefaults = AppEnvironment.defaults,
        uploadCheckInterval: Duration = .seconds(5)
    ) {
        self.service = service
        self.defaults = defaults
        self.uploadCheckInterval = uploadCheckInterval
        // Earlier builds recorded local iCloud writes as successful uploads.
        // Discard that timestamp once, then replace it only after iOS confirms upload.
        if defaults.integer(forKey: "cloudBackupUploadVerificationVersion") < 1 {
            defaults.removeObject(forKey: "cloudBackupLastSuccess")
            defaults.set(1, forKey: "cloudBackupUploadVerificationVersion")
        }
        // UI automation keeps its own library: it must never exchange sessions with the real iCloud.
        let initialEnabled = AppEnvironment.testRunID == nil && (defaults.object(forKey: "cloudBackupEnabled") as? Bool ?? true)
        deletedEverywhereIDs = Self.storedIDs(forKey: "cloudDeletedEverywhereIDs", in: defaults)
        pendingDeletionIDs = Self.storedIDs(forKey: "cloudPendingDeletionIDs", in: defaults)
        locallyRemovedIDs = Self.storedIDs(forKey: "cloudLocallyRemovedIDs", in: defaults)
        pendingDeletionCount = pendingDeletionIDs.count
        enabled = initialEnabled
        lastBackupAt = defaults.object(forKey: "cloudBackupLastSuccess") as? Date
        lastSyncAt = defaults.object(forKey: "cloudLastSync") as? Date
        phase = initialEnabled ? .checking : .disabled
    }

    /// `busy` lists sessions recorded or processed on this device right now; synchronisation
    /// leaves them alone until the work is done.
    func start(capture: CaptureController, busy: @escaping @MainActor () -> Set<UUID> = { [] }, every interval: Duration? = nil) {
        busyIDs = busy
        Task { await retryPendingDeletions() }
        guard enabled else { phase = .disabled; return }
        Task {
            await capture.waitUntilLoaded()
            await syncNow(capture: capture)
            scheduleBackup(capture: capture, delay: .zero)
        }
        periodicTask?.cancel()
        guard let interval else { return }
        periodicTask = Task { [weak self, weak capture] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard let self, let capture else { return }
                await self.syncNow(capture: capture)
            }
        }
    }

    /// True only when the backup is enabled, every change has reached iCloud, and this exact
    /// version of the session and its audio are in the backup: deleting the local copy then
    /// loses nothing. A session the backup skipped (missing or empty audio) is never reported safe.
    func isRecoverable(_ session: Session) async -> Bool {
        guard enabled, phase == .ready, !hasPendingChanges else { return false }
        return await service.contains(session)
    }

    func setEnabled(_ value: Bool, capture: CaptureController) {
        enabled = value
        defaults.set(value, forKey: "cloudBackupEnabled")
        scheduledTask?.cancel()
        uploadVerificationTask?.cancel()
        message = nil
        if value {
            Task {
                await syncNow(capture: capture)
                scheduleBackup(capture: capture, delay: .zero)
            }
        } else {
            // A pass still running is cancelled and must not report over the disabled state.
            runGeneration += 1
            cancelWork?(); cancelWork = nil
            backupDeferred = false
            phase = .disabled; hasPendingChanges = false
            // Without Tembra's iCloud copy, the device backup is the only one left.
            setExcludedFromDeviceBackup(false, ids: capture.sessions.map(\.id), store: capture.store)
        }
    }

    /// Runs the file work of one pass as a task that turning synchronisation off can cancel.
    private func perform<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let run = runGeneration
        let task = Task { try await work() }
        cancelWork = { task.cancel() }
        defer { if run == runGeneration { cancelWork = nil } }
        return try await task.value
    }

    /// Under the lock screen the records at rest cannot be read: a pass would see an empty
    /// library. It is simply left for the next time the app is opened.
    private var libraryIsReadable: Bool {
        #if os(iOS)
        UIApplication.shared.isProtectedDataAvailable
        #else
        true
        #endif
    }

    private func setExcludedFromDeviceBackup(_ excluded: Bool, ids: [UUID], store: SessionStore?) {
        #if os(iOS)
        guard let store, !ids.isEmpty else { return }
        Task.detached(priority: .utility) { for id in ids { store.setExcludedFromDeviceBackup(excluded, for: id) } }
        #endif
    }

    func scheduleBackup(capture: CaptureController, delay: Duration = .seconds(2)) {
        guard enabled else { return }
        changeGeneration += 1
        hasPendingChanges = !capture.sessions.isEmpty
        guard !phase.isProcessing else { backupDeferred = true; return }
        scheduledTask?.cancel()
        uploadVerificationTask?.cancel()
        scheduledTask = Task { [weak self, weak capture] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let capture else { return }
            await self.backupNow(capture: capture)
        }
    }

    func backupNow(capture: CaptureController) async {
        guard enabled, !phase.isProcessing, capture.loaded, let localStore = capture.store else { return }
        guard libraryIsReadable else { hasPendingChanges = !capture.sessions.isEmpty; return }
        let startingGeneration = changeGeneration
        let run = runGeneration
        uploadVerificationTask?.cancel()
        phase = .backingUp
        message = nil
        do {
            // Work in progress here is uploaded once finished, not at every intermediate step.
            let busy = busyIDs()
            let sessions = capture.sessions.filter { !deletedEverywhereIDs.contains($0.id) && !busy.contains($0.id) }
            let service = service
            let (result, count, pendingFiles) = try await perform { try await service.backup(sessions, localStore: localStore) }
            guard run == runGeneration else { return }
            backupCount = count
            uploadedStore = localStore
            uploadedIDs = sessions.filter { $0.audioSHA256 != nil && $0.state != .recording && $0.state != .paused }.map(\.id)
            if pendingFiles > 0 {
                phase = .pendingUpload
                hasPendingChanges = true
                message = pendingUploadMessage(pendingFiles)
            } else {
                markUploadComplete(copiedSessions: result.copiedSessions, localSessionCount: capture.sessions.count)
            }
            if changeGeneration != startingGeneration {
                scheduleBackup(capture: capture)
            } else if pendingFiles > 0 {
                monitorUpload()
            }
        } catch {
            guard run == runGeneration else { return }
            if case BackupError.iCloudUnavailable = error { phase = .unavailable } else { phase = .failed }
            hasPendingChanges = !capture.sessions.isEmpty
            message = error.localizedDescription
        }
    }

    private func pendingUploadMessage(_ count: Int) -> String {
        #if os(macOS)
        String(localized: "La copie est préparée sur ce Mac. iCloud doit encore envoyer \(count) fichiers.")
        #else
        String(localized: "La copie est préparée sur cet iPhone. iCloud doit encore envoyer \(count) fichiers.")
        #endif
    }

    private func markUploadComplete(copiedSessions: Int, localSessionCount: Int) {
        let date = Date()
        lastBackupAt = date
        defaults.set(date, forKey: "cloudBackupLastSuccess")
        hasPendingChanges = false
        phase = .ready
        setExcludedFromDeviceBackup(true, ids: uploadedIDs, store: uploadedStore)
        if copiedSessions > 0 {
            message = String(localized: "\(copiedSessions) séances envoyées dans iCloud.")
        } else if localSessionCount == 0 {
            message = String(localized: "Aucune séance à sauvegarder.")
        } else {
            message = String(localized: "Les fichiers de sauvegarde sont présents dans iCloud.")
        }
    }

    private func monitorUpload() {
        uploadVerificationTask?.cancel()
        uploadVerificationTask = Task { [weak self] in
            for _ in 0..<12 {
                guard let self else { return }
                do { try await Task.sleep(for: self.uploadCheckInterval) } catch { return }
                guard self.enabled, self.phase == .pendingUpload else { return }
                do {
                    let pending = try await self.service.pendingUploadCount()
                    if pending == 0 {
                        self.markUploadComplete(copiedSessions: 0, localSessionCount: self.backupCount)
                        return
                    }
                    self.message = self.pendingUploadMessage(pending)
                } catch BackupError.iCloudUnavailable {
                    self.phase = .unavailable
                    self.message = BackupError.iCloudUnavailable.localizedDescription
                    return
                } catch {
                    self.phase = .failed
                    self.message = error.localizedDescription
                    return
                }
            }
        }
    }

    /// Brings in sessions and changes made on the other devices. Runs quietly: only the
    /// outcome is reported, never a blocking alert.
    func syncNow(capture: CaptureController) async {
        guard enabled, !phase.isProcessing, capture.loaded, libraryIsReadable, let localStore = capture.store else { return }
        let previous = phase
        let run = runGeneration
        phase = .syncing
        do {
            let service = service
            let excluded = deletedEverywhereIDs.union(locallyRemovedIDs), busy = currentBusyIDs(capture: capture), known = syncMemory
            let (plan, memory, count) = try await perform {
                try await service.prepareSync(localStore: localStore, excluding: excluded, busy: busy, memory: known)
            }
            guard run == runGeneration else {
                // Turned off meanwhile: sessions already installed are shown, nothing else is reported.
                capture.refresh(plan.added)
                return
            }
            // Applied here, on the main actor and without suspension: every local edit, new job
            // or deletion made during the download is seen before a merged copy is written.
            let busyNow = currentBusyIDs(capture: capture)
            syncMemory = memory
            let result = CloudBackupStore.apply(plan, to: localStore, isBusy: { busyNow.contains($0) }, memory: &syncMemory)
            backupCount = count
            // Only the sessions this pass touched are read again, and none counts as a local
            // change: receiving from iCloud never schedules an upload by itself.
            capture.refresh(result.added + result.updated)
            for id in result.removed { capture.remove(id, local: false) }
            waitingForAudio = result.waitingForAudio.count
            syncMessage = Self.describe(result)
            lastSyncAt = Date()
            defaults.set(lastSyncAt, forKey: "cloudLastSync")
            phase = previous == .pendingUpload || previous == .failed ? previous : .ready
            if previous == .checking || previous == .unavailable { message = nil }
            if phase == .pendingUpload { monitorUpload() }
        } catch {
            guard run == runGeneration else { return }
            if case BackupError.iCloudUnavailable = error { phase = .unavailable } else { phase = .failed }
            message = error.localizedDescription
        }
        if backupDeferred {
            backupDeferred = false
            scheduleBackup(capture: capture, delay: .seconds(1))
        }
    }

    private func currentBusyIDs(capture: CaptureController) -> Set<UUID> {
        var busy = busyIDs()
        if let current = capture.current?.id { busy.insert(current) }
        return busy
    }

    private static func describe(_ result: SyncResult) -> String? {
        var parts: [String] = []
        let added = result.added.count, updated = result.updated.count, removed = result.removed.count
        let waiting = result.waitingForAudio.count, rejected = result.rejected.count
        if added > 0 { parts.append(String(localized: "\(added) séances reçues", comment: "Sync summary item, joined with “ · ”")) }
        if updated > 0 { parts.append(String(localized: "\(updated) séances mises à jour", comment: "Sync summary item, joined with “ · ”")) }
        if removed > 0 { parts.append(String(localized: "\(removed) séances supprimées depuis un autre appareil", comment: "Sync summary item, joined with “ · ”")) }
        if waiting > 0 { parts.append(String(localized: "\(waiting) audios en cours de téléchargement", comment: "Sync summary item, joined with “ · ”")) }
        if rejected > 0 { parts.append(String(localized: "\(rejected) copies iCloud refusées : audio altéré", comment: "Sync summary item, joined with “ · ”")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + "."
    }

    /// Manual recovery: also reinstalls sessions previously removed from this device only.
    func restore(capture: CaptureController) async {
        guard enabled, !phase.isProcessing else { return }
        locallyRemovedIDs.removeAll()
        persistDeletions()
        await syncNow(capture: capture)
        guard phase == .ready else { return }
        if let syncMessage {
            message = syncMessage
        } else if backupCount == 0 {
            message = String(localized: "Aucune sauvegarde Tembra trouvée dans iCloud.")
        } else {
            #if os(macOS)
            message = String(localized: "Toutes les séances sauvegardées sont déjà présentes sur ce Mac.")
            #else
            message = String(localized: "Toutes les séances sauvegardées sont déjà présentes sur cet iPhone.")
            #endif
        }
    }

    /// Removes the session here only; other devices and the iCloud copy keep it.
    func deleteLocally(_ session: Session, capture: CaptureController) throws {
        try capture.delete(session)
        locallyRemovedIDs.insert(session.id)
        persistDeletions()
    }

    func deleteEverywhere(_ session: Session, capture: CaptureController) async throws {
        let id = session.id
        let wasExcluded = deletedEverywhereIDs.contains(id)
        let wasPending = pendingDeletionIDs.contains(id)
        deletedEverywhereIDs.insert(id)
        pendingDeletionIDs.insert(id)
        persistDeletions()
        do {
            try capture.delete(session)
        } catch {
            if !wasExcluded { deletedEverywhereIDs.remove(id) }
            if !wasPending { pendingDeletionIDs.remove(id) }
            persistDeletions()
            throw error
        }
        await retryPendingDeletions()
    }

    func retryPendingDeletions() async {
        guard !deletingBackups, !pendingDeletionIDs.isEmpty else { return }
        deletingBackups = true
        defer { deletingBackups = false }
        while let id = pendingDeletionIDs.sorted(by: { $0.uuidString < $1.uuidString }).first {
            do {
                backupCount = try await service.deleteBackup(id)
                pendingDeletionIDs.remove(id)
                persistDeletions()
                deletionMessage = pendingDeletionIDs.isEmpty
                    ? String(localized: "La demande de suppression a été transmise à iCloud et à vos autres appareils.")
                    : String(localized: "\(pendingDeletionIDs.count) suppressions iCloud en attente.")
            } catch {
                deletionMessage = String(localized: "Suppression iCloud en attente : \(error.localizedDescription)")
                return
            }
        }
    }

    private func persistDeletions() {
        defaults.set(deletedEverywhereIDs.map(\.uuidString).sorted(), forKey: "cloudDeletedEverywhereIDs")
        defaults.set(pendingDeletionIDs.map(\.uuidString).sorted(), forKey: "cloudPendingDeletionIDs")
        defaults.set(locallyRemovedIDs.map(\.uuidString).sorted(), forKey: "cloudLocallyRemovedIDs")
        pendingDeletionCount = pendingDeletionIDs.count
    }

    private static func storedIDs(forKey key: String, in defaults: UserDefaults) -> Set<UUID> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }
}
