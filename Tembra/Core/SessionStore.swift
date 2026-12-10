import Foundation
import CryptoKit

/// One atomic JSON record per session: one damaged record never erases the library.
public struct SessionStore: Sendable {
    public let root: URL
    public init(root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #if os(iOS)
        // Default for whatever is created below: readable only while the iPhone is unlocked,
        // or still open (a recording in progress keeps writing under the lock screen).
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: root.path)
        #else
        // Outside any sandbox: other accounts and apps have no business reading the library.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        #endif
    }

    /// Moves the sessions of an earlier library location into `root` (Tembra for Mac 1.0.0 kept
    /// them in the shared `Application Support/Sessions`). Only folders named after a session and
    /// holding a session record are moved, so a folder of the same name belonging to another app
    /// is left untouched; a session already present at the destination is never overwritten.
    /// The old folder is removed once nothing else is left in it. Returns the number moved.
    @discardableResult public static func migrateLegacyLibrary(from legacy: URL, to root: URL) throws -> Int {
        let fm = FileManager.default
        guard legacy.standardizedFileURL != root.standardizedFileURL, fm.fileExists(atPath: legacy.path) else { return 0 }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var moved = 0
        for item in try fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: [.isDirectoryKey]) {
            guard UUID(uuidString: item.lastPathComponent) != nil,
                  (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  fm.fileExists(atPath: item.appendingPathComponent("session.json").path) else { continue }
            let target = root.appendingPathComponent(item.lastPathComponent, isDirectory: true)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try fm.moveItem(at: item, to: target)
            moved += 1
        }
        let left = (try? fm.contentsOfDirectory(atPath: legacy.path))?.filter { $0 != ".DS_Store" } ?? ["?"]
        if left.isEmpty { try? fm.removeItem(at: legacy) }
        return moved
    }
    public func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func audioURL(_ session: Session) -> URL { directory(session.id).appendingPathComponent("audio.caf") }
    private func recordURL(_ id: UUID) -> URL { directory(id).appendingPathComponent("session.json") }

    /// Compact and deterministic: sorted keys keep revision hashes stable, and the record stays
    /// about a third smaller than an indented one.
    public static func encode(_ session: Session) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(session)
    }

    /// `touch` marks a local change. Synchronisation writes merged copies without touching,
    /// so two devices converge instead of re-stamping each other's revisions forever.
    @discardableResult public func save(_ input: Session, touch: Bool = true) throws -> Session {
        var session = input
        if touch { session.updatedAt = Date() }
        guard session.schemaVersion == 1, session.audioFilename == "audio.caf", session.duration.isFinite, session.duration >= 0 else { throw StoreError.invalidData }
        let dir = directory(session.id)
        let isNew = !FileManager.default.fileExists(atPath: dir.path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try Self.encode(session)
        #if os(iOS)
        // A capture in progress must stay writable and finalisable under the lock screen, where
        // a closed file of the stricter class can no longer be reopened. Everything at rest is
        // only readable while the iPhone is unlocked.
        let capturing = session.state == .recording || session.state == .paused
        if isNew, capturing {
            // The audio file the recorder is about to create inherits this class.
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: dir.path)
        }
        try data.write(to: recordURL(session.id), options: [.atomic, capturing ? .completeFileProtectionUntilFirstUserAuthentication : .completeFileProtectionUnlessOpen])
        #else
        _ = isNew
        try data.write(to: recordURL(session.id), options: .atomic)
        #endif
        return session
    }

    /// Applies the at-rest protection class to a session that is no longer being recorded:
    /// its folder, record and audio. Harmless when repeated; a no-op outside iOS.
    public func protectAtRest(_ id: UUID) {
        #if os(iOS)
        let dir = directory(id)
        for path in [dir.path, dir.appendingPathComponent("session.json").path, dir.appendingPathComponent("audio.caf").path]
            where FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: path)
        }
        #endif
    }

    /// Leaves a session out of the device backup once Tembra's own iCloud copy holds it, so the
    /// same audio is not stored twice in iCloud. Cleared again when that copy is no longer kept.
    public func setExcludedFromDeviceBackup(_ excluded: Bool, for id: UUID) {
        var dir = directory(id)
        guard FileManager.default.fileExists(atPath: dir.path),
              (try? dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != excluded else { return }
        var values = URLResourceValues(); values.isExcludedFromBackup = excluded
        try? dir.setResourceValues(values)
    }

    public func load(_ id: UUID) throws -> Session {
        let session = try JSONDecoder().decode(Session.self, from: Data(contentsOf: recordURL(id)))
        guard session.schemaVersion == 1 else { throw StoreError.unsupportedSchema }
        guard session.id == id, session.audioFilename == "audio.caf", session.duration.isFinite, session.duration >= 0 else { throw StoreError.invalidData }
        return session
    }
    public func list() throws -> (sessions: [Session], unreadable: Int) {
        var sessions: [Session] = []; var unreadable = 0
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            do { sessions.append(try load(id)) } catch { unreadable += 1 }
        }
        return (sessions.sorted { $0.createdAt > $1.createdAt }, unreadable)
    }
    public func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: directory(id)) }
    public func seal(_ input: Session, duration: Double) throws -> Session {
        var session = input
        let url = audioURL(session)
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, duration.isFinite, duration > 0 else { throw StoreError.missingAudio }
        session.audioBytes = Int64(size)
        session.audioSHA256 = try Self.digest(url)
        session.duration = duration
        let saved = try save(session)
        if saved.state != .recording && saved.state != .paused { protectAtRest(saved.id) }
        return saved
    }
    public static func digest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return hex(hash.finalize())
    }
    public static func digest(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    private static func hex(_ digest: SHA256.Digest) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var bytes = [UInt8](); bytes.reserveCapacity(64)
        for byte in digest { bytes.append(digits[Int(byte >> 4)]); bytes.append(digits[Int(byte & 0x0f)]) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// A lowercase SHA-256 in hexadecimal. Hashes read from iCloud or from a synchronised record
    /// become file names: anything else (`../…`, a path) is refused before it reaches a path.
    public static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
}
