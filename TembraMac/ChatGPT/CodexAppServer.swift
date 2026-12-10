import Foundation
import Security
import Synchronization

enum ChatGPTError: LocalizedError {
    case engineMissing, engineUntrusted, disconnected, timeout, rejected(String?), protocolError, notConnected, cancelled, unfinished(String?)

    var errorDescription: String? {
        switch self {
        case .engineMissing:
            String(localized: "Le moteur ChatGPT (Codex) est introuvable. Installez ou mettez à jour l’app ChatGPT pour Mac, puis réessayez.")
        case .engineUntrusted:
            String(localized: "Le moteur ChatGPT (Codex) trouvé sur ce Mac n’est pas signé par OpenAI : Tembra ne le lance pas. Réinstallez l’app ChatGPT pour Mac depuis le site d’OpenAI, puis réessayez.")
        case .disconnected: String(localized: "La connexion au moteur ChatGPT a été interrompue. Réessayez.")
        case .timeout: String(localized: "Le moteur ChatGPT ne répond pas. Réessayez ou reconnectez ChatGPT dans Réglages.")
        case .rejected(let detail):
            detail.map { String(localized: "OpenAI n’a pas accepté la demande. Vérifiez la connexion et les limites de votre abonnement. (\($0))") }
                ?? String(localized: "OpenAI n’a pas accepté la demande. Vérifiez la connexion et les limites de votre abonnement.")
        case .protocolError: String(localized: "La réponse du moteur ChatGPT n’est pas compatible avec cette version de Tembra.")
        case .notConnected: String(localized: "Connectez ChatGPT dans Réglages > ChatGPT avant de lancer une analyse.")
        case .cancelled: String(localized: "Analyse arrêtée. Aucun compte rendu n’a été enregistré.")
        case .unfinished(let detail):
            detail.map { String(localized: "L’analyse n’a pas abouti. Vérifiez les limites de votre abonnement ou réessayez. (\($0))") }
                ?? String(localized: "L’analyse n’a pas abouti. Vérifiez les limites de votre abonnement ou réessayez.")
        }
    }
}

/// Private Codex app-server run over stdio, with its own CODEX_HOME: Tembra never reads the
/// desktop Codex configuration, instructions or sessions, and exposes no tool to the model.
@MainActor final class CodexAppServer {
    var onEvent: (@MainActor (String, JSONValue) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var errors: FileHandle?
    private var reader: Task<Void, Never>?
    private var buffer = Data()
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var generation = UUID()
    private var starting: Task<Void, any Error>?
    private(set) var ready = false
    let home: URL

    /// Capabilities an analysis never needs. Only names known to the installed engine are
    /// passed: an unknown one makes the server refuse to start.
    static let unwantedFeatures: Set<String> = [
        "shell_tool", "unified_exec", "unified_exec_tty", "unified_exec_zsh_fork", "shell_snapshot",
        "apps", "plugins", "remote_plugin", "browser_use", "browser_use_external", "browser_use_full_cdp_access",
        "in_app_browser", "computer_use", "code_mode_host", "image_generation", "view_image", "multi_agent",
        "skill_search", "tool_suggest", "hooks", "goals", "workspace_dependencies", "in_app_local_automation",
        "realtime_conversation", "sleep_tool", "worktrees", "daemon_auto_start", "daemon_updates", "in_app_updates",
        "mcp_connection_sharing", "mcp_lazy_stdio_startup", "mcp_oauth_refresh_coordination", "skill_mcp_dependency_install",
        "plugin_sharing", "browser_annotation_api", "code_mode_host_output_truncation", "code_mode_interrupt",
        "in_app_chat", "in_app_dictation", "in_app_voice"
    ]

    /// Developer ID team of OpenAI, the only signer whose engine Tembra runs.
    nonisolated static let engineTeam = "2DC432GLL2"

    init(home: URL? = nil) {
        self.home = home ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tembra/ChatGPT", isDirectory: true)
    }

    /// Official engine shipped with the ChatGPT or Codex apps, or the Codex command-line tool.
    nonisolated private static var candidates: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "\(home)/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "\(home)/.local/bin/codex",
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex"
        ].map(URL.init(fileURLWithPath:)).filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Whether an engine is installed at all. Cheap: it only looks for the file, and says
    /// nothing about who signed it (`trustedEngine` does, when the engine is about to run).
    nonisolated static func locateEngine() -> URL? { candidates.first }

    /// The program a located engine really runs. The apps ship a small launcher script next to
    /// the engine; a script carries no signature, so Tembra runs the signed program it points to.
    nonisolated static func executable(for engine: URL) -> URL {
        let resolved = engine.resolvingSymlinksInPath()
        let bundled = resolved.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CodexCLI.app/Contents/MacOS/codex")
        return FileManager.default.isExecutableFile(atPath: bundled.path) ? bundled.resolvingSymlinksInPath() : resolved
    }

    /// True when the file is signed with a Developer ID of OpenAI's team and has not been
    /// altered since. A script, an ad hoc signature or another developer's program are refused:
    /// any of them would otherwise receive the transcript and the ChatGPT sign-in.
    nonisolated static func isTrusted(_ executable: URL) -> Bool {
        guard let identity = EngineIdentity(executable) else { return false }
        if let known = verdicts.withLock({ $0[identity] }) { return known }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(engineTeam)\""
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let trusted = SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess
            && code.map { SecStaticCodeCheckValidity($0, flags, requirement) == errSecSuccess } == true
        // Remembered for this exact file only: replacing or editing it changes its identity.
        verdicts.withLock { $0[identity] = trusted }
        return trusted
    }

    /// The first installed engine that passes the signature check, as the file to run.
    /// Reads the whole program once (about a second): never called on the main thread.
    nonisolated static func trustedEngine() throws -> URL {
        let found = candidates.map(executable(for:))
        guard !found.isEmpty else { throw ChatGPTError.engineMissing }
        guard let engine = found.first(where: isTrusted) else { throw ChatGPTError.engineUntrusted }
        return engine
    }

    /// One file as it is now. The change time moves with any write to the file or its
    /// attributes and cannot be set back, unlike the modification date.
    private struct EngineIdentity: Hashable, Sendable {
        let path: String, inode: UInt64, size: Int64, modified: Int, modifiedNano: Int, changed: Int, changedNano: Int
        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            path = url.path; inode = UInt64(info.st_ino); size = Int64(info.st_size)
            modified = info.st_mtimespec.tv_sec; modifiedNano = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec; changedNano = info.st_ctimespec.tv_nsec
        }
    }
    nonisolated private static let verdicts = Mutex<[EngineIdentity: Bool]>([:])
    nonisolated private static let featureLists = Mutex<[EngineIdentity: Set<String>]>([:])

    /// Concurrent callers (launch restore, Connect, Analyser) share one start.
    func start() async throws {
        if ready { return }
        if let starting { return try await starting.value }
        let attempt = Task { try await launch() }
        starting = attempt
        defer { starting = nil }
        try await attempt.value
    }

    private func launch() async throws {
        guard process == nil else { throw ChatGPTError.disconnected }
        let engine = try await Task.detached(priority: .userInitiated) { try Self.trustedEngine() }.value
        guard process == nil else { throw ChatGPTError.disconnected }
        // The engine may exit while Tembra is writing to it: that write must fail, not end the app.
        signal(SIGPIPE, SIG_IGN)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let workspace = home.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "CODEX_HOME": home.path, "TMPDIR": NSTemporaryDirectory()]
        let disabled = try await Task.detached { try Self.knownFeatures(engine: engine, environment: environment) }.value
            .intersection(Self.unwantedFeatures).sorted()

        let stamp = UUID(); generation = stamp
        let task = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        task.executableURL = engine
        task.arguments = ["app-server",
                          "-c", "cli_auth_credentials_store=\"keyring\"",
                          "-c", "web_search=\"disabled\"",
                          "-c", "analytics.enabled=false",
                          // Tembra's private home has no configuration; this also ignores any
                          // server a later version would read from elsewhere.
                          "-c", "mcp_servers={}"] + disabled.flatMap { ["--disable", $0] }
        task.environment = environment
        task.currentDirectoryURL = workspace
        task.standardInput = stdin; task.standardOutput = stdout; task.standardError = stderr
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors = stderr.fileHandleForReading
        // One queue, read by one task: the pieces of a long answer reach `receive` in the order
        // they were written, and the end of the output arrives after the last of them.
        let (chunks, feed) = AsyncStream.makeStream(of: Data.self)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil; feed.finish() } else { feed.yield(bytes) }
        }
        // Drained without logging: it may contain sign-in URLs or excerpts of the session.
        stderr.fileHandleForReading.readabilityHandler = { handle in
            if handle.availableData.isEmpty { handle.readabilityHandler = nil }
        }
        task.terminationHandler = { _ in feed.finish() }
        reader = Task { [weak self] in
            for await bytes in chunks {
                guard let self, self.generation == stamp else { return }
                self.receive(bytes)
            }
            if let self, self.generation == stamp { self.finish() }
        }
        process = task
        do {
            try task.run()
            _ = try await call("initialize", [
                "clientInfo": ["name": "tembra", "title": "Tembra", "version": .string(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")],
                "capabilities": ["experimentalApi": true]
            ])
            try write(["method": "initialized"])
            ready = true
        } catch { stop(); throw error }
    }

    /// Asked once per engine file; an engine that does not answer is stopped after ten seconds
    /// instead of holding the start forever.
    nonisolated private static func knownFeatures(engine: URL, environment: [String: String]) throws -> Set<String> {
        let identity = EngineIdentity(engine)
        if let identity, let known = featureLists.withLock({ $0[identity] }) { return known }
        let task = Process(), output = Pipe()
        task.executableURL = engine
        task.arguments = ["features", "list"]
        task.environment = environment
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let pid = task.processIdentifier
        let watchdog = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(10), execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        watchdog.cancel()
        guard task.terminationReason == .exit, task.terminationStatus == 0 else { throw ChatGPTError.timeout }
        let features = Set(String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            line.split(separator: " ", omittingEmptySubsequences: true).first.map(String.init)
        })
        if let identity { featureLists.withLock { $0[identity] = features } }
        return features
    }

    func call(_ method: String, _ params: JSONValue = [:], timeout: Duration = .seconds(45)) async throws -> JSONValue {
        try Task.checkCancellation()
        guard process?.isRunning == true else { throw ChatGPTError.disconnected }
        nextID += 1; let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                do { try write(["id": .number(Double(id)), "method": .string(method), "params": params]) }
                catch { pending.removeValue(forKey: id)?.resume(throwing: error); return }
                deadlines[id] = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.resolve(id, error: ChatGPTError.timeout)
                }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.resolve(id, error: CancellationError()) } }
    }

    private func write(_ message: JSONValue) throws {
        guard let input else { throw ChatGPTError.disconnected }
        var data = try message.data(); data.append(10)
        try input.write(contentsOf: data)
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        guard buffer.count <= 16_000_000 else { stop(); return }
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard !line.isEmpty, let message = try? JSONDecoder().decode(JSONValue.self, from: line) else { continue }
            if let method = message["method"].text {
                if message["id"] != .null {
                    // Tembra offers no tool and no approval: every server request is declined.
                    try? write(["id": message["id"], "error": ["code": -32601, "message": "Not available in Tembra"]])
                } else {
                    onEvent?(method, message["params"])
                }
            } else if let id = message["id"].integer {
                deadlines.removeValue(forKey: id)?.cancel()
                if message["error"] != .null {
                    pending.removeValue(forKey: id)?.resume(throwing: ChatGPTError.rejected(message["error"]["message"].text))
                } else {
                    pending.removeValue(forKey: id)?.resume(returning: message["result"])
                }
            }
        }
    }

    private func resolve(_ id: Int, error: any Error) {
        deadlines.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    func stop() {
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        finish()
    }

    /// Ends the engine between uses without reporting a disconnection: the sign-in stays in
    /// the keychain and the next call starts it again. `force` also ends it under a request
    /// still waiting for its answer, which then fails as disconnected.
    func suspend(force: Bool = false) {
        guard force || pending.isEmpty else { return }
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        finish(notify: false)
    }

    private func finish(notify: Bool = true) {
        let wasActive = process != nil && notify
        generation = UUID()
        ready = false; process = nil
        reader?.cancel(); reader = nil
        // Handlers keep firing at end of file unless removed.
        output?.readabilityHandler = nil; errors?.readabilityHandler = nil
        try? input?.close(); try? output?.close(); try? errors?.close()
        input = nil; output = nil; errors = nil; buffer = Data()
        for id in Array(pending.keys) { resolve(id, error: ChatGPTError.disconnected) }
        if wasActive { onEvent?("tembra/disconnected", [:]) }
    }
}
