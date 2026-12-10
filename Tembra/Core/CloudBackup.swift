import Foundation

public struct BackupManifest: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let sessionID: UUID
    public let sessionSchemaVersion: Int
    public let revision: String
    public let sessionSHA256: String
    public let audioSHA256: String
    public let audioBytes: Int64
    public let sessionCreatedAt: Date
    public let backedUpAt: Date
    /// Install that wrote this revision. Absent from revisions written before synchronisation.
    public var deviceID: String? = nil
}

public struct BackupResult: Sendable, Equatable {
    public let copiedSessions: Int
    public let unchangedSessions: Int
    public let copiedAudioBytes: Int64
}

public struct RestoreResult: Sendable, Equatable {
    public let restoredSessions: Int
    public let existingSessions: Int
}

public struct SyncResult: Sendable, Equatable {
    /// Sessions installed from another device.
    public var added: [UUID] = []
    /// Local sessions enriched with changes made elsewhere.
    public var updated: [UUID] = []
    /// Local sessions removed because they were deleted everywhere from another device.
    public var removed: [UUID] = []
    /// Remote sessions whose audio is still downloading; retried on the next pass.
    public var waitingForAudio: [UUID] = []
    /// Remote copies whose audio failed its integrity check; local data is left untouched.
    public var rejected: [UUID] = []
    public init() {}
    public var changedLibrary: Bool { !added.isEmpty || !updated.isEmpty || !removed.isEmpty }
}

/// Outcome of reading iCloud: sessions already installed, plus changes to local sessions
/// that still have to be applied where the app edits sessions.
public struct SyncPlan: Sendable {
    public struct RemoteCopy: Sendable {
        public let session: Session
        let completeRevisions: Set<String>?
    }
    public var merges: [RemoteCopy] = []
    public var removals: [UUID] = []
    public var added: [UUID] = []
    public var waitingForAudio: [UUID] = []
    public var rejected: [UUID] = []
    public init() {}
}

/// Remembers immutable revision manifests between passes so a periodic sync only reads new files.
public struct SyncMemory: Sendable {
    fileprivate var manifests: [String: BackupManifest] = [:]
    fileprivate var merged: [UUID: Set<String>] = [:]
    public init() {}
}

public enum BackupError: LocalizedError, Equatable {
    case iCloudUnavailable
    case invalidBackup
    case missingAudio
    case audioIntegrity
    case sessionIntegrity

    public var errorDescription: String? {
        switch self {
        case .iCloudUnavailable:
            String(localized: "iCloud Drive est indisponible. Vérifiez la connexion iCloud et l’accès à iCloud Drive dans Réglages.")
        case .invalidBackup:
            String(localized: "Une copie iCloud est incomplète ou incompatible. Les données locales ont été conservées.")
        case .missingAudio:
            String(localized: "L’audio de cette séance est absent. La copie iCloud n’a pas été modifiée.")
        case .audioIntegrity:
            String(localized: "L’intégrité d’un audio iCloud n’a pas pu être vérifiée. Les données locales ont été conservées.")
        case .sessionIntegrity:
            String(localized: "L’intégrité d’une séance iCloud n’a pas pu être vérifiée. Les données locales ont été conservées.")
        }
    }
}

/// A versioned, content-addressed backup. Audio is stored once per hash while
/// every metadata/transcript revision remains restorable.
public struct CloudBackupStore: Sendable {
    public static let formatVersion = 1
    public let root: URL

    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Whether iCloud holds this exact version of the session and its audio, so that deleting
    /// the local copy loses nothing. False for a session the backup skipped (missing or empty
    /// audio) or changed since the last pass.
    public func contains(_ session: Session) -> Bool {
        guard let data = try? Self.encodeSession(session),
              let audio = session.audioSHA256, SessionStore.isSHA256(audio) else { return false }
        let sessionRoot = root.appendingPathComponent(session.id.uuidString, isDirectory: true)
        let revision = sessionRoot.appendingPathComponent("versions", isDirectory: true)
            .appendingPathComponent(SessionStore.digest(data), isDirectory: true)
        return FileManager.default.fileExists(atPath: revision.path)
            && Self.exists(sessionRoot.appendingPathComponent("audio", isDirectory: true).appendingPathComponent("\(audio).caf"))
    }

    public func backup(_ sessions: [Session], from local: SessionStore, deviceID: String? = nil, now: Date = Date()) throws -> BackupResult {
        var copiedSessions = 0
        var unchangedSessions = 0
        var copiedAudioBytes: Int64 = 0
        let deleted = try tombstones()

        for session in sessions where session.state != .recording && session.state != .paused && !deleted.contains(session.id) {
            let audioURL = local.audioURL(session)
            guard FileManager.default.fileExists(atPath: audioURL.path) else { continue }
            let size = Int64(try audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0 else { continue }

            let sessionData = try Self.encodeSession(session)
            let sessionHash = SessionStore.digest(sessionData)
            let sessionRoot = root.appendingPathComponent(session.id.uuidString, isDirectory: true)
            let audioDirectory = sessionRoot.appendingPathComponent("audio", isDirectory: true)
            let versionsDirectory = sessionRoot.appendingPathComponent("versions", isDirectory: true)
            let revisionDirectory = versionsDirectory.appendingPathComponent(sessionHash, isDirectory: true)
            // Nothing changed since the last pass: avoid re-reading hundreds of megabytes of audio.
            if let known = session.audioSHA256, SessionStore.isSHA256(known), Self.exists(audioDirectory.appendingPathComponent("\(known).caf")),
               FileManager.default.fileExists(atPath: revisionDirectory.path) {
                unchangedSessions += 1
                continue
            }

            let actualAudioHash = try SessionStore.digest(audioURL)
            if let expected = session.audioSHA256, expected != actualAudioHash { throw BackupError.audioIntegrity }
            if session.audioBytes > 0, session.audioBytes != size { throw BackupError.audioIntegrity }
            try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: versionsDirectory, withIntermediateDirectories: true)
            try cleanupStaging(in: versionsDirectory)

            // Audio is content-addressed: an existing file (even one iCloud evicted from this
            // device) already holds these bytes, and every install verifies them again.
            let remoteAudio = audioDirectory.appendingPathComponent("\(actualAudioHash).caf")
            if !Self.exists(remoteAudio) {
                let stagedAudio = audioDirectory.appendingPathComponent(".staging-\(UUID().uuidString).caf")
                defer { try? FileManager.default.removeItem(at: stagedAudio) }
                try FileManager.default.copyItem(at: audioURL, to: stagedAudio)
                guard try SessionStore.digest(stagedAudio) == actualAudioHash else { throw BackupError.audioIntegrity }
                try FileManager.default.moveItem(at: stagedAudio, to: remoteAudio)
                copiedAudioBytes += size
            }

            if FileManager.default.fileExists(atPath: revisionDirectory.path) {
                unchangedSessions += 1
                continue
            }

            let staging = versionsDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try sessionData.write(to: staging.appendingPathComponent("session.json"), options: .atomic)
            let manifest = BackupManifest(
                schemaVersion: Self.formatVersion,
                sessionID: session.id,
                sessionSchemaVersion: session.schemaVersion,
                revision: sessionHash,
                sessionSHA256: sessionHash,
                audioSHA256: actualAudioHash,
                audioBytes: size,
                sessionCreatedAt: session.createdAt,
                backedUpAt: now,
                deviceID: deviceID
            )
            try Self.encodeManifest(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            try FileManager.default.moveItem(at: staging, to: revisionDirectory)
            if let deviceID { pruneRevisions(in: versionsDirectory, deviceID: deviceID, keeping: 8) }
            copiedSessions += 1
        }

        return BackupResult(copiedSessions: copiedSessions, unchangedSessions: unchangedSessions, copiedAudioBytes: copiedAudioBytes)
    }

    public func restoreMissing(into local: SessionStore, excluding excludedIDs: Set<UUID> = []) throws -> RestoreResult {
        let existing = Set(try local.list().sessions.map(\.id))
        var restoredIDs = existing
        var restored = 0
        var skipped = 0

        guard FileManager.default.fileExists(atPath: root.path) else {
            return RestoreResult(restoredSessions: 0, existingSessions: 0)
        }

        let deleted = try tombstones()
        for sessionRoot in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard let id = UUID(uuidString: sessionRoot.lastPathComponent) else { continue }
            guard !excludedIDs.contains(id), !deleted.contains(id) else { continue }
            if restoredIDs.contains(id) { skipped += 1; continue }
            guard let candidate = try latestValidVersion(in: sessionRoot, expectedID: id) else { continue }

            let audioURL = sessionRoot.appendingPathComponent("audio/\(candidate.manifest.audioSHA256).caf")
            guard FileManager.default.fileExists(atPath: audioURL.path) else { throw BackupError.missingAudio }
            let audioSize = Int64(try audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard audioSize == candidate.manifest.audioBytes,
                  try SessionStore.digest(audioURL) == candidate.manifest.audioSHA256 else {
                throw BackupError.audioIntegrity
            }

            let staging = local.root.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try candidate.sessionData.write(to: staging.appendingPathComponent("session.json"), options: .atomic)
            try FileManager.default.copyItem(at: audioURL, to: staging.appendingPathComponent("audio.caf"))
            guard try SessionStore.digest(staging.appendingPathComponent("audio.caf")) == candidate.manifest.audioSHA256 else {
                throw BackupError.audioIntegrity
            }

            let destination = local.directory(id)
            guard !FileManager.default.fileExists(atPath: destination.path) else { skipped += 1; continue }
            try FileManager.default.moveItem(at: staging, to: destination)
            local.protectAtRest(id)
            restoredIDs.insert(id)
            restored += 1
        }
        return RestoreResult(restoredSessions: restored, existingSessions: skipped)
    }

    public func backupCount() throws -> Int {
        guard FileManager.default.fileExists(atPath: root.path) else { return 0 }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .compactMap { UUID(uuidString: $0.lastPathComponent) }.count
    }

    /// Removes the copy and leaves a tombstone so other devices delete their copy too
    /// instead of uploading it again.
    @discardableResult public func deleteBackup(_ id: UUID, now: Date = Date()) throws -> Bool {
        try writeTombstone(id, now: now)
        let target = root.appendingPathComponent(id.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: target.path) else { return false }
        try FileManager.default.removeItem(at: target)
        return true
    }

    public var tombstoneDirectory: URL { root.appendingPathComponent("deleted", isDirectory: true) }

    public func tombstones() throws -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: tombstoneDirectory.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: tombstoneDirectory.path).compactMap { name in
            // iCloud may present a not-yet-downloaded file as a hidden ".<name>.icloud" placeholder.
            let logical = name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(7)) : name
            return UUID(uuidString: (logical as NSString).deletingPathExtension)
        })
    }

    private func writeTombstone(_ id: UUID, now: Date) throws {
        try FileManager.default.createDirectory(at: tombstoneDirectory, withIntermediateDirectories: true)
        let marker = tombstoneDirectory.appendingPathComponent("\(id.uuidString).json")
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(["deletedAt": now]).write(to: marker, options: .atomic)
    }

    /// Two-way pass in one call (used by tests and tools); the app splits it in
    /// `prepareSync` off the main thread and `apply` on the thread that edits sessions.
    public func synchronize(
        into local: SessionStore,
        excluding excludedIDs: Set<UUID> = [],
        busy: Set<UUID> = [],
        memory: inout SyncMemory,
        audioIsAvailable: (URL) -> Bool = { _ in true }
    ) throws -> SyncResult {
        let plan = try prepareSync(into: local, excluding: excludedIDs, busy: busy, memory: &memory, audioIsAvailable: audioIsAvailable)
        return Self.apply(plan, to: local, isBusy: { busy.contains($0) }, memory: &memory)
    }

    /// Reads what other devices wrote. Sessions absent here are installed directly (nothing
    /// local can conflict with them); merges and deletions of local sessions are returned for
    /// `apply`, which must run where the app edits sessions so no concurrent edit is lost.
    ///
    /// - `excluding`: sessions this device must not reinstall (deleted locally on purpose).
    /// - `busy`: local sessions currently recorded or processed here; left untouched until later.
    /// - `audioIsAvailable`: whether a remote audio file is fully present on this device.
    public func prepareSync(
        into local: SessionStore,
        excluding excludedIDs: Set<UUID> = [],
        busy: Set<UUID> = [],
        memory: inout SyncMemory,
        audioIsAvailable: (URL) -> Bool = { _ in true }
    ) throws -> SyncPlan {
        var plan = SyncPlan()
        guard FileManager.default.fileExists(atPath: root.path) else { return plan }
        Self.removeInterruptedInstalls(in: local.root)
        let localSessions = Dictionary(try local.list().sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

        let deleted = try tombstones()
        plan.removals = deleted.filter { localSessions[$0] != nil && !busy.contains($0) }.sorted { $0.uuidString < $1.uuidString }

        for sessionRoot in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: sessionRoot.lastPathComponent),
                  !deleted.contains(id), !busy.contains(id) else { continue }
            let existing = localSessions[id]
            if existing == nil, excludedIDs.contains(id) { continue }
            let heads = try newestRevisions(in: sessionRoot, expectedID: id, memory: &memory)
            guard !heads.isEmpty else { continue }
            // Already merged revisions add nothing to a local copy; a missing copy is always installed.
            if existing != nil, memory.merged[id] == Set(heads.values.map { $0.manifest.revision }) { continue }
            guard let remote = latestSession(from: heads, expectedID: id, preferredAudio: existing?.audioSHA256) else { continue }
            if let existing {
                // A different or unfinished recording under the same identifier is never merged.
                guard existing.audioSHA256 == remote.manifest.audioSHA256 else { continue }
                plan.merges.append(SyncPlan.RemoteCopy(session: remote.session, completeRevisions: remote.completeRevisions))
                continue
            }

            let audioURL = sessionRoot.appendingPathComponent("audio/\(remote.manifest.audioSHA256).caf")
            guard audioIsAvailable(audioURL), FileManager.default.fileExists(atPath: audioURL.path) else {
                plan.waitingForAudio.append(id)
                continue
            }
            let audioSize = Int64(try audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard audioSize == remote.manifest.audioBytes, try SessionStore.digest(audioURL) == remote.manifest.audioSHA256 else {
                // One damaged copy must not block the rest of the library.
                plan.rejected.append(id)
                continue
            }
            let staging = local.root.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try Self.encodeSession(remote.session).write(to: staging.appendingPathComponent("session.json"), options: .atomic)
            try FileManager.default.copyItem(at: audioURL, to: staging.appendingPathComponent("audio.caf"))
            guard try SessionStore.digest(staging.appendingPathComponent("audio.caf")) == remote.manifest.audioSHA256 else {
                plan.rejected.append(id)
                continue
            }
            let destination = local.directory(id)
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try FileManager.default.moveItem(at: staging, to: destination)
            local.protectAtRest(id)
            if let complete = remote.completeRevisions { memory.merged[id] = complete }
            plan.added.append(id)
        }
        return plan
    }

    /// Applies merges and deletions against the current local copies. Call it where sessions
    /// are edited (the main actor in the app) and without suspending, so each session is
    /// re-read, checked and written with no edit in between.
    public static func apply(_ plan: SyncPlan, to local: SessionStore, isBusy: (UUID) -> Bool, memory: inout SyncMemory) -> SyncResult {
        var result = SyncResult()
        result.added = plan.added
        result.waitingForAudio = plan.waitingForAudio
        result.rejected = plan.rejected
        for id in plan.removals where !isBusy(id) {
            guard (try? local.delete(id)) != nil else { continue }
            result.removed.append(id)
        }
        for copy in plan.merges {
            let id = copy.session.id
            // Re-read now: the local copy may have been edited, deleted or put to work meanwhile.
            guard !isBusy(id), FileManager.default.fileExists(atPath: local.directory(id).path),
                  let current = try? local.load(id), current.audioSHA256 == copy.session.audioSHA256 else { continue }
            let merged = current.merged(with: copy.session)
            if merged != current {
                guard (try? local.save(merged, touch: false)) != nil else { continue }
                result.updated.append(id)
            }
            // A revision still downloading was skipped: keep retrying until every one was read.
            if let complete = copy.completeRevisions { memory.merged[id] = complete }
        }
        return result
    }

    /// Revisions of one session grouped by the device that wrote them, newest first.
    private func newestRevisions(
        in sessionRoot: URL,
        expectedID: UUID,
        memory: inout SyncMemory
    ) throws -> [String: (url: URL, manifest: BackupManifest, older: [(URL, BackupManifest)])] {
        let versions = sessionRoot.appendingPathComponent("versions", isDirectory: true)
        guard FileManager.default.fileExists(atPath: versions.path) else { return [:] }
        var byDevice: [String: [(URL, BackupManifest)]] = [:]
        for revision in try FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)
            where !revision.lastPathComponent.hasPrefix(".") {
            let key = "\(expectedID.uuidString)/\(revision.lastPathComponent)"
            let manifest: BackupManifest
            if let known = memory.manifests[key] {
                manifest = known
            } else {
                guard let data = try? Data(contentsOf: revision.appendingPathComponent("manifest.json")),
                      let decoded = try? Self.decodeManifest(data),
                      decoded.schemaVersion == Self.formatVersion,
                      decoded.sessionID == expectedID,
                      decoded.revision == revision.lastPathComponent,
                      Self.hasValidHashes(decoded) else { continue }
                memory.manifests[key] = decoded
                manifest = decoded
            }
            byDevice[manifest.deviceID ?? "", default: []].append((revision, manifest))
        }
        return byDevice.mapValues { revisions in
            let sorted = revisions.sorted { ($0.1.backedUpAt, $0.1.revision) > ($1.1.backedUpAt, $1.1.revision) }
            return (sorted[0].0, sorted[0].1, Array(sorted.dropFirst()))
        }
    }

    /// Latest readable revision of each device, merged into one session. `completeRevisions`
    /// is nil when a newest revision could not be read yet (still downloading, damaged).
    private func latestSession(
        from heads: [String: (url: URL, manifest: BackupManifest, older: [(URL, BackupManifest)])],
        expectedID: UUID,
        preferredAudio: String?
    ) -> (session: Session, manifest: BackupManifest, completeRevisions: Set<String>?)? {
        var sessions: [(Session, BackupManifest)] = []
        var readAllHeads = true
        for device in heads.keys.sorted() {
            let head = heads[device]!
            // An unreadable or altered revision falls back to the previous one from that device.
            for (index, (revision, manifest)) in ([(head.url, head.manifest)] + head.older).enumerated() {
                guard let data = try? Data(contentsOf: revision.appendingPathComponent("session.json")),
                      manifest.sessionSHA256 == SessionStore.digest(data),
                      let session = try? JSONDecoder().decode(Session.self, from: data),
                      Self.isRestorable(session, id: expectedID, manifest: manifest) else { continue }
                if index > 0 { readAllHeads = false }
                sessions.append((session, manifest))
                break
            }
            if !sessions.contains(where: { $0.1.deviceID ?? "" == device }) { readAllHeads = false }
        }
        // Revisions of one session share a single recording; any other audio is ignored.
        let audio = preferredAudio.flatMap { hash in sessions.contains { $0.1.audioSHA256 == hash } ? hash : nil }
            ?? sessions.first?.1.audioSHA256
        let compatible = sessions.filter { $0.1.audioSHA256 == audio }
        guard let newest = compatible.max(by: { $0.1.backedUpAt < $1.1.backedUpAt }) else { return nil }
        let merged = compatible.map(\.0).reduce(newest.0) { $0.merged(with: $1) }
        return (merged, newest.1, readAllHeads ? Set(heads.values.map { $0.manifest.revision }) : nil)
    }

    private static func exists(_ url: URL) -> Bool {
        // iOS shows a file not downloaded to this device as a hidden ".<name>.icloud" placeholder.
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return FileManager.default.fileExists(atPath: url.path) || FileManager.default.fileExists(atPath: placeholder.path)
    }

    private static func removeInterruptedInstalls(in directory: URL) {
        for item in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
            where item.lastPathComponent.hasPrefix(".restore-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private static func isRestorable(_ session: Session, id: UUID, manifest: BackupManifest) -> Bool {
        session.id == id && session.schemaVersion == manifest.sessionSchemaVersion && session.schemaVersion == 1 &&
            session.audioFilename == "audio.caf" && session.duration.isFinite && session.duration >= 0 &&
            session.state != .recording && session.state != .paused && describesAudio(session, of: manifest)
    }

    /// Every hash of a manifest names a file or a folder of the backup. A manifest written by
    /// anything else than Tembra (`../…`, an absolute path) is ignored before any path is built.
    static func hasValidHashes(_ manifest: BackupManifest) -> Bool {
        SessionStore.isSHA256(manifest.revision) && SessionStore.isSHA256(manifest.sessionSHA256) &&
            SessionStore.isSHA256(manifest.audioSHA256) && manifest.audioBytes >= 0
    }

    /// The record of a revision describes the audio its manifest points to, or no audio yet.
    private static func describesAudio(_ session: Session, of manifest: BackupManifest) -> Bool {
        session.audioSHA256 == nil || session.audioSHA256 == manifest.audioSHA256
    }

    /// Older revisions from this device are covered by its newer ones: every list in a session
    /// only grows, so keeping a few recent revisions preserves all content.
    private func pruneRevisions(in versions: URL, deviceID: String, keeping count: Int) {
        guard let revisions = try? FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil) else { return }
        let mine = revisions.compactMap { revision -> (URL, Date)? in
            guard let data = try? Data(contentsOf: revision.appendingPathComponent("manifest.json")),
                  let manifest = try? Self.decodeManifest(data), manifest.deviceID == deviceID else { return nil }
            return (revision, manifest.backedUpAt)
        }.sorted { $0.1 > $1.1 }
        for (revision, _) in mine.dropFirst(count) { try? FileManager.default.removeItem(at: revision) }
    }

    private func latestValidVersion(in sessionRoot: URL, expectedID: UUID) throws -> (manifest: BackupManifest, sessionData: Data)? {
        let versions = sessionRoot.appendingPathComponent("versions", isDirectory: true)
        guard FileManager.default.fileExists(atPath: versions.path) else { return nil }
        var candidates: [(BackupManifest, Data)] = []
        for revision in try FileManager.default.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil)
            where !revision.lastPathComponent.hasPrefix(".staging-") {
            let manifestURL = revision.appendingPathComponent("manifest.json")
            let sessionURL = revision.appendingPathComponent("session.json")
            guard let manifestData = try? Data(contentsOf: manifestURL),
                  let manifest = try? Self.decodeManifest(manifestData),
                  let sessionData = try? Data(contentsOf: sessionURL) else { continue }
            guard manifest.schemaVersion == Self.formatVersion,
                  manifest.sessionID == expectedID,
                  manifest.revision == revision.lastPathComponent,
                  Self.hasValidHashes(manifest),
                  manifest.sessionSHA256 == SessionStore.digest(sessionData),
                  let session = try? JSONDecoder().decode(Session.self, from: sessionData),
                  session.id == expectedID,
                  session.schemaVersion == manifest.sessionSchemaVersion,
                  session.schemaVersion == 1,
                  session.audioFilename == "audio.caf",
                  session.duration.isFinite,
                  session.duration >= 0,
                  Self.describesAudio(session, of: manifest) else { continue }
            candidates.append((manifest, sessionData))
        }
        guard let latest = candidates.max(by: { $0.0.backedUpAt < $1.0.backedUpAt }) else { return nil }
        return latest
    }

    private func cleanupStaging(in directory: URL) throws {
        for item in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where item.lastPathComponent.hasPrefix(".staging-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private static func encodeSession(_ session: Session) throws -> Data { try SessionStore.encode(session) }

    private static func encodeManifest(_ manifest: BackupManifest) throws -> Data {
        let encoder = JSONEncoder()
        // Fractional seconds: two revisions written in the same second stay ordered.
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var box = encoder.singleValueContainer()
            try box.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(manifest)
    }

    private static func decodeManifest(_ data: Data) throws -> BackupManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let precise = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return precise }
            return try Date(text, strategy: .iso8601)
        }
        return try decoder.decode(BackupManifest.self, from: data)
    }
}
