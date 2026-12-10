import Foundation
import Observation

struct ChatGPTModel: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let efforts: [String]
    let defaultEffort: String
    let isDefault: Bool
}

/// ChatGPT sign-in with the user's own subscription, through the official Codex engine.
/// One analysis = one ephemeral thread containing a single session's transcript.
@MainActor @Observable final class ChatGPTService {
    private(set) var engineAvailable = CodexAppServer.locateEngine() != nil
    private(set) var connected = false
    private(set) var accountLabel: String?
    private(set) var connecting = false
    private(set) var loginURL: URL?
    private(set) var models: [ChatGPTModel] = []
    private(set) var error: String?
    var modelID: String { didSet { defaults.set(modelID, forKey: "chatgptModel") } }
    var effort: String { didSet { defaults.set(effort, forKey: "chatgptEffort") } }

    /// Session being analysed and the visible step; nil when idle.
    private(set) var activeSessionID: UUID?
    private(set) var step: String?
    private(set) var receivedCharacters = 0

    @ObservationIgnored private let server: CodexAppServer
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loginID: String?
    @ObservationIgnored private var authGeneration = UUID()
    @ObservationIgnored private var turn: (thread: String, id: String?)?
    @ObservationIgnored private var answer = ""
    @ObservationIgnored private var completion: CheckedContinuation<String, any Error>?
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    /// The request that stops a cancelled turn inside the engine. The engine is kept alive
    /// until it has been sent, and the next analysis waits for it.
    @ObservationIgnored private var interruptTask: Task<Void, Never>?
    /// Provider declared in the engine configuration; nil means the signed-in ChatGPT account.
    @ObservationIgnored private var modelProvider: String?

    init(server: CodexAppServer = CodexAppServer(), defaults: UserDefaults = AppEnvironment.defaults) {
        self.server = server
        self.defaults = defaults
        modelID = defaults.string(forKey: "chatgptModel") ?? ""
        effort = defaults.string(forKey: "chatgptEffort") ?? ""
        server.onEvent = { [weak self] method, params in self?.event(method, params) }
    }

    var isAnalyzing: Bool { activeSessionID != nil }
    var selectedModel: ChatGPTModel? { models.first { $0.id == modelID } }

    /// Restores a previous sign-in quietly; never opens a browser.
    func restore() async {
        engineAvailable = CodexAppServer.locateEngine() != nil
        guard engineAvailable, !connected, !connecting,
              FileManager.default.fileExists(atPath: server.home.path) else { return }
        do {
            try await server.start()
            let account = try await server.call("account/read", ["refreshToken": false])
            if account["account"]["type"].text == "chatgpt" { try await apply(account["account"], stamp: authGeneration) }
            idle()
        } catch { self.error = error.localizedDescription }
    }

    /// Looks for the engine again (the ChatGPT app may have been installed since launch) and
    /// quietly restores a previous sign-in once it is there.
    func recheckEngine() async {
        let found = CodexAppServer.locateEngine() != nil
        guard found != engineAvailable || (found && !connected) else { return }
        engineAvailable = found
        if found { await restore() }
    }

    /// Reads the account again with a token refresh and reloads the models: recovers an
    /// expired session or an empty model list without signing out.
    func reloadAccount() async {
        guard engineAvailable, !connecting, !isAnalyzing else { return }
        connecting = true; error = nil
        defer { connecting = false }
        let stamp = authGeneration
        do {
            try await server.start()
            let account = try await server.call("account/read", ["refreshToken": true])
            guard stamp == authGeneration else { return }
            if account["account"]["type"].text == "chatgpt" {
                try await apply(account["account"], stamp: stamp)
                if models.isEmpty { error = String(localized: "Votre compte ChatGPT ne propose aucun modèle utilisable par Codex pour le moment.") }
            } else {
                connected = false; accountLabel = nil; models = []
                error = String(localized: "La session ChatGPT a expiré. Reconnectez-vous.")
            }
            idle()
        } catch { self.error = error.localizedDescription }
    }

    func connect() async {
        guard !connecting, !isAnalyzing else { return }
        connecting = true; error = nil
        let stamp = UUID(); authGeneration = stamp
        do {
            try await server.start()
            let account = try await server.call("account/read", ["refreshToken": false])
            guard stamp == authGeneration else { return }
            if account["account"]["type"].text == "chatgpt" {
                try await apply(account["account"], stamp: stamp)
                connecting = false
                idle()
                return
            }
            let login = try await server.call("account/login/start", ["type": "chatgpt"])
            guard stamp == authGeneration else { return }
            guard let text = login["authUrl"].text, let url = URL(string: text), Self.isOfficialSignIn(url),
                  let id = login["loginId"].text else { throw ChatGPTError.protocolError }
            loginURL = url; loginID = id
        } catch {
            guard stamp == authGeneration else { return }
            connecting = false
            self.error = error.localizedDescription
        }
    }

    static func isOfficialSignIn(_ url: URL) -> Bool {
        url.scheme == "https" && ["auth.openai.com", "chatgpt.com"].contains(url.host?.lowercased() ?? "") &&
            url.user == nil && url.password == nil
    }

    func cancelLogin() {
        authGeneration = UUID()
        if let loginID { Task { _ = try? await server.call("account/login/cancel", ["loginId": .string(loginID)]) } }
        loginID = nil; loginURL = nil; connecting = false
    }

    func logout() async {
        guard !isAnalyzing else { return }
        authGeneration = UUID()
        do {
            try await server.start()
            _ = try await server.call("account/logout", [:])
        }
        catch { self.error = String(localized: "La déconnexion n’a pas abouti. Réessayez."); return }
        connected = false; accountLabel = nil; models = []; loginURL = nil; loginID = nil
        server.stop()
    }

    private func apply(_ account: JSONValue, stamp: UUID) async throws {
        guard stamp == authGeneration, account["type"].text == "chatgpt" else { throw ChatGPTError.notConnected }
        connected = true
        accountLabel = account["email"].text ?? String(localized: "Compte ChatGPT connecté")
        error = nil
        try await loadModels()
    }

    private func loadModels() async throws {
        var cursor: JSONValue = nil
        var result: [ChatGPTModel] = []
        var visited = Set<String>()
        repeat {
            let response = try await server.call("model/list", ["limit": 100, "includeHidden": false, "cursor": cursor])
            result += response["data"].list.compactMap { row in
                guard let id = row["model"].text ?? row["id"].text, !row["hidden"].flag else { return nil }
                return ChatGPTModel(
                    id: id, name: row["displayName"].text ?? id,
                    efforts: row["supportedReasoningEfforts"].list.compactMap { $0["reasoningEffort"].text },
                    defaultEffort: row["defaultReasoningEffort"].text ?? "", isDefault: row["isDefault"].flag
                )
            }
            cursor = response["nextCursor"]
            if cursor != .null {
                guard let key = cursor.text, visited.insert(key).inserted, visited.count <= 50 else { throw ChatGPTError.protocolError }
            }
        } while cursor != .null
        models = result
        if !result.contains(where: { $0.id == modelID }) { modelID = result.first(where: \.isDefault)?.id ?? result.first?.id ?? "" }
        if let model = selectedModel, !model.efforts.contains(effort) { effort = model.defaultEffort }
    }

    /// Sends the selected transcript of one session and returns the validated analysis.
    /// Nothing is stored here: the caller saves the result into the session.
    func analyze(_ request: AnalysisRequest) async throws -> String {
        guard connected, let model = selectedModel else { throw ChatGPTError.notConnected }
        guard !isAnalyzing else { throw ChatGPTError.cancelled }
        activeSessionID = request.sessionID
        // Set before the first suspension: nothing else can start meanwhile.
        defer { activeSessionID = nil; step = nil; turn = nil; completion = nil; idle() }
        await interruptTask?.value
        try Task.checkCancellation()
        receivedCharacters = 0; answer = ""; error = nil
        step = String(localized: "Connexion à ChatGPT")
        try await server.start()
        var threadParams: [String: JSONValue] = [
            "model": .string(model.id),
            "ephemeral": true,
            "approvalPolicy": "never",
            "sandbox": "read-only",
            "cwd": .string(server.home.appendingPathComponent("workspace").path),
            "baseInstructions": .string(request.instructions)
        ]
        if let modelProvider { threadParams["modelProvider"] = .string(modelProvider) }
        let thread = try await server.call("thread/start", .object(threadParams))
        guard let threadID = thread["thread"]["id"].text else { throw ChatGPTError.protocolError }
        try Task.checkCancellation()
        turn = (threadID, nil)
        step = String(localized: "Rédaction du compte rendu par \(model.name)")
        var params: [String: JSONValue] = [
            "threadId": .string(threadID),
            "model": .string(model.id),
            "input": [["type": "text", "text": .string(request.prompt)]],
            "outputSchema": try JSONValue.parse(AnalysisRequest.outputSchema)
        ]
        if !effort.isEmpty, model.efforts.contains(effort) { params["effort"] = .string(effort) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                turnTask = Task {
                    do {
                        let started = try await server.call("turn/start", .object(params))
                        if turn?.id == nil { turn?.id = started["turn"]["id"].text }
                        // A one-hour session is long, but a turn that runs 15 minutes has stalled.
                        try await Task.sleep(for: .seconds(900))
                        finishTurn(.failure(ChatGPTError.timeout))
                    } catch is CancellationError {
                    } catch {
                        finishTurn(.failure(error))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelAnalysis() }
        }
    }

    /// The engine only runs while it is needed; never stopped under a running analysis.
    private func idle() {
        if !isAnalyzing, !connecting, interruptTask == nil { server.suspend() }
    }

    #if DEBUG
    /// Tests only: sends analyses to a local fixture provider instead of a ChatGPT account.
    func useFixtureProvider(_ provider: String, model: String) {
        modelProvider = provider
        models = [ChatGPTModel(id: model, name: "Fixture", efforts: [], defaultEffort: "", isDefault: true)]
        modelID = model
        connected = true
    }
    #endif

    func cancelAnalysis() {
        guard let turn, completion != nil else { return }
        let previous = interruptTask
        interruptTask = Task {
            await previous?.value
            if let id = turn.id {
                _ = try? await server.call("turn/interrupt", ["threadId": .string(turn.thread), "turnId": .string(id)], timeout: .seconds(10))
            }
            interruptTask = nil
            // A turn cancelled before the engine named it cannot be interrupted by name: ending
            // the engine is what stops it from writing a report nobody is waiting for.
            if !isAnalyzing, !connecting { server.suspend(force: turn.id == nil) }
        }
        finishTurn(.failure(ChatGPTError.cancelled))
    }

    private func finishTurn(_ result: Result<String, any Error>) {
        guard let completion else { return }
        self.completion = nil
        turnTask?.cancel(); turnTask = nil
        completion.resume(with: result)
    }

    private func event(_ method: String, _ params: JSONValue) {
        switch method {
        case "account/login/completed":
            guard let loginID, params["loginId"].text == nil || params["loginId"].text == loginID else { return }
            let stamp = authGeneration
            self.loginID = nil; loginURL = nil; connecting = false
            guard params["success"].flag else {
                error = params["error"].text.map { String(localized: "Connexion ChatGPT non terminée : \($0)") }
                    ?? String(localized: "Connexion ChatGPT non terminée.")
                return
            }
            Task {
                do {
                    let result = try await server.call("account/read", ["refreshToken": false])
                    try await apply(result["account"], stamp: stamp)
                    idle()
                } catch { if stamp == authGeneration { self.error = error.localizedDescription } }
            }
        case "tembra/disconnected":
            authGeneration = UUID()
            connected = false; connecting = false; loginURL = nil; loginID = nil
            finishTurn(.failure(ChatGPTError.disconnected))
        default:
            guard let turn, params["threadId"].text == turn.thread else { return }
            let eventTurn = params["turnId"].text ?? params["turn"]["id"].text
            if method == "turn/started", turn.id == nil { self.turn?.id = eventTurn; return }
            guard turn.id == nil || eventTurn == turn.id else { return }
            switch method {
            case "item/agentMessage/delta":
                receivedCharacters += params["delta"].text?.count ?? 0
            case "item/completed" where params["item"]["type"].text == "agentMessage":
                // The last agent message of the turn is the structured answer.
                answer = params["item"]["text"].text ?? answer
            case "turn/completed":
                let status = params["turn"]["status"].text
                if status == "completed", !answer.isEmpty {
                    finishTurn(.success(answer))
                } else {
                    finishTurn(.failure(ChatGPTError.unfinished(params["turn"]["error"]["message"].text)))
                }
            case "error" where params["willRetry"].flag == false:
                finishTurn(.failure(ChatGPTError.unfinished(params["error"]["message"].text)))
            default: break
            }
        }
    }
}
