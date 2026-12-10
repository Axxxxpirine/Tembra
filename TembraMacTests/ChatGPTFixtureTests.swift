import Foundation
import Testing

private final class BundleToken {}

/// Runs the real Codex engine installed on this Mac against a local stand-in for the OpenAI
/// API: no account, no network, no window. Verifies what Tembra actually sends and accepts.
@MainActor
@Suite(.enabled(if: CodexAppServer.locateEngine() != nil, "Moteur Codex non installé"))
struct ChatGPTFixtureTests {
    private func session() -> Session {
        var session = Session(title: "Rendez-vous fictif")
        session.state = .saved; session.duration = 12; session.audioSHA256 = "fixture"
        let marie = Speaker(id: UUID(), label: "Intervenant 1", name: "Marie")
        let paul = Speaker(id: UUID(), label: "Intervenant 2", name: nil)
        session.speakers = [marie, paul]
        session.transcripts = [Transcript(segments: [
            .init(start: 0, end: 4, text: "On valide le devis.", speakerID: marie.id),
            .init(start: 5, end: 9, text: "J’envoie le planning vendredi.", speakerID: paul.id)
        ])]
        return session
    }

    @Test func analysisTravelsThroughTheEngineWithoutToolsAndIsValidated() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("tembra-chatgpt-\(UUID().uuidString)", isDirectory: true)
        let home = base.appendingPathComponent("home", isDirectory: true)
        let record = base.appendingPathComponent("request.json")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let script = try #require(Bundle(for: BundleToken.self).url(forResource: "fixture_provider", withExtension: "py"))
        let provider = Process(), output = Pipe()
        provider.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        provider.arguments = [script.path, record.path]
        provider.standardOutput = output
        try provider.run()
        defer { provider.terminate() }
        let portLine = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let port = try #require(Int(portLine.trimmingCharacters(in: .whitespacesAndNewlines)))
        try """
        [model_providers.fixture]
        name = "Fixture"
        base_url = "http://127.0.0.1:\(port)/v1"
        wire_api = "responses"
        requires_openai_auth = false
        supports_websockets = false
        """.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)

        let engine = CodexAppServer(home: home)
        defer { engine.stop() }
        let service = ChatGPTService(server: engine, defaults: UserDefaults(suiteName: "tembra.tests.\(UUID().uuidString)")!)
        service.useFixtureProvider("fixture", model: "fixture-model")

        let session = session()
        let request = try AnalysisRequest(session: session)
        let answer = try await service.analyze(request)
        #expect(!service.isAnalyzing)
        #expect(service.receivedCharacters > 0)

        let (analysis, discarded) = try request.analysis(from: answer, against: session, provider: "ChatGPT · Fixture")
        #expect(discarded == 1)
        #expect(analysis.decisions.first?.sourceIDs == [session.transcripts[0].segments[0].id])
        #expect(analysis.decisions.first?.ownerID == session.speakers[0].id)
        #expect(analysis.actions.first?.dueText == "vendredi")

        let sent = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        // Recent engines send the base instructions as an input message rather than in "instructions".
        func strings(_ value: Any) -> [String] {
            if let text = value as? String { return [text] }
            if let list = value as? [Any] { return list.flatMap(strings) }
            if let object = value as? [String: Any] { return object.values.flatMap(strings) }
            return []
        }
        #expect(strings(sent).contains { $0.contains(request.instructions) })
        let format = (sent["text"] as? [String: Any])?["format"] as? [String: Any]
        #expect(format?["type"] as? String == "json_schema")
        #expect(format?["strict"] as? Bool == true)
        let tools = (sent["tools"] as? [[String: Any]] ?? []).compactMap { ($0["name"] ?? $0["type"]) as? String }
        let forbidden = ["shell", "exec_command", "write_stdin", "apply_patch", "web_search", "view_image", "image_generation", "exec"]
        #expect(tools.allSatisfy { !forbidden.contains($0) }, "Outils exposés : \(tools)")
        let input = String(decoding: try JSONSerialization.data(withJSONObject: sent["input"] ?? []), as: UTF8.self)
        #expect(input.contains("On valide le devis."))
        #expect(input.contains("- V1 : Marie"))
    }
}

/// Who may be run as « the engine »: it receives the transcript and the ChatGPT sign-in.
struct EngineTrustTests {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tembra-engine-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func programsNotSignedByOpenAIAreRefused() throws {
        // Signed, but by Apple.
        #expect(!CodexAppServer.isTrusted(URL(fileURLWithPath: "/bin/ls")))
        // A script carries no signature at all.
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        #expect(!CodexAppServer.isTrusted(script))
        #expect(!CodexAppServer.isTrusted(folder.appendingPathComponent("absent")))
        #expect(!CodexAppServer.isTrusted(folder))
    }

    @Test(.enabled(if: CodexAppServer.locateEngine() != nil, "Moteur Codex non installé"))
    func theInstalledEngineIsAcceptedAsASignedProgramNotAsItsLauncherScript() throws {
        let engine = try CodexAppServer.trustedEngine()
        #expect(CodexAppServer.isTrusted(engine))
        let start = try #require(try FileHandle(forReadingFrom: engine).read(upToCount: 2))
        #expect(start != Data("#!".utf8))
    }

    @Test(.enabled(if: CodexAppServer.locateEngine() != nil, "Moteur Codex non installé"))
    func anAlteredCopyOfTheEngineIsRefused() throws {
        let engine = try CodexAppServer.trustedEngine()
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        // A program signed inside an app is only valid with that app around it.
        let bundle = engine.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let copy: URL
        if bundle.pathExtension == "app" {
            let copiedBundle = folder.appendingPathComponent(bundle.lastPathComponent, isDirectory: true)
            try FileManager.default.copyItem(at: bundle, to: copiedBundle)
            copy = copiedBundle.appendingPathComponent("Contents/MacOS/\(engine.lastPathComponent)")
        } else {
            copy = folder.appendingPathComponent("codex")
            try FileManager.default.copyItem(at: engine, to: copy)
        }
        #expect(CodexAppServer.isTrusted(copy))
        // One byte changed in the middle of the program: the verdict above must not be reused.
        let handle = try FileHandle(forUpdating: copy)
        let middle = try handle.seekToEnd() / 2
        try handle.seek(toOffset: middle)
        let byte = try #require(try handle.read(upToCount: 1)?.first)
        try handle.seek(toOffset: middle)
        try handle.write(contentsOf: Data([byte ^ 0xFF]))
        try handle.close()
        #expect(!CodexAppServer.isTrusted(copy))
    }
}
