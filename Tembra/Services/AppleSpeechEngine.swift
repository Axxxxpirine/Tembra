import Foundation
import Speech
import AVFoundation

struct SpeechAvailability: Sendable {
    enum Status: Sendable { case ready, needsDownload, unavailable }
    var status: Status
    var detail: String
}
enum LocalSpeechEvent: Sendable {
    case stage(TranscriptionStage)
    case segment(TranscriptSegment)
}
protocol LocalSpeechEngine: Sendable {
    func availability(for language: SpeechLanguage) async -> SpeechAvailability
    /// The transcriber locale used for this language on this device ("de-CH"), nil when unsupported.
    func locale(for language: SpeechLanguage) async -> Locale?
    func transcribe(url: URL, locale: Locale, receive: @escaping @Sendable (LocalSpeechEvent) async throws -> Void) async throws
}
actor AppleSpeechEngine: LocalSpeechEngine {
    func locale(for language: SpeechLanguage) async -> Locale? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let supported = Set(await SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) })
        return language.candidates().first(where: supported.contains).map(Locale.init(identifier:))
    }
    private func module(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }
    func availability(for language: SpeechLanguage) async -> SpeechAvailability {
        let name = language.displayName
        guard let locale = await locale(for: language) else {
            return SpeechAvailability(status: .unavailable, detail: String(localized: "La transcription en \(name) n’est pas disponible sur cet appareil. La capture et l’écoute restent disponibles."))
        }
        let status = await AssetInventory.status(forModules: [module(locale: locale)])
        if status == .installed { return SpeechAvailability(status: .ready, detail: String(localized: "Modèle \(name) disponible. Le traitement de l’audio reste sur cet appareil.")) }
        guard status != .unsupported else {
            return SpeechAvailability(status: .unavailable, detail: String(localized: "Le modèle \(name) n’est pas compatible avec cet appareil."))
        }
        return SpeechAvailability(status: .needsDownload, detail: String(localized: "Le premier traitement en \(name) téléchargera le modèle depuis Apple. Votre audio ne sera pas envoyé."))
    }
    /// The system lets an app keep only a few languages reserved. Once that many have been
    /// used, reserving one more fails until another is given back: the ones not needed now are
    /// released first (their models stay installed as long as the system keeps them).
    private func reserve(_ locale: Locale) async throws {
        let wanted = locale.identifier(.bcp47)
        var reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47) == wanted }) {
            while reserved.count >= max(1, AssetInventory.maximumReservedLocales), let other = reserved.first {
                await AssetInventory.release(reservedLocale: other)
                reserved.removeFirst()
            }
        }
        do { try await AssetInventory.reserve(locale: locale) }
        catch is CancellationError { throw CancellationError() }
        catch { throw LocalSpeechError.assets }
    }
    func transcribe(url: URL, locale: Locale, receive: @escaping @Sendable (LocalSpeechEvent) async throws -> Void) async throws {
        try Task.checkCancellation()
        let transcriber = module(locale: locale)
        try await reserve(locale)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await receive(.stage(.downloading))
            try await withTaskCancellationHandler {
                try await installation.downloadAndInstall()
            } onCancel: { installation.progress.cancel() }
        }
        try Task.checkCancellation()
        try await receive(.stage(.transcribing))
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await result in transcriber.results {
                        try Task.checkCancellation()
                        guard result.isFinal else { continue }
                        let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { continue }
                        let words = result.text.runs.compactMap { run -> TranscriptWord? in
                            guard let timeRange = run.audioTimeRange else { return nil }
                            let word = String(result.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                            let start = timeRange.start.seconds, end = CMTimeRangeGetEnd(timeRange).seconds
                            // An indefinite time gives NaN: such a word keeps its text in the
                            // passage but takes no part in telling the voices apart.
                            guard !word.isEmpty, start.isFinite, end.isFinite, end >= start else { return nil }
                            return TranscriptWord(start: start, end: end, text: word)
                        }
                        let segment = TranscriptSegment(start: result.range.start.seconds,
                                                        end: CMTimeRangeGetEnd(result.range).seconds,
                                                        text: text,
                                                        words: words.isEmpty ? nil : words)
                        try await receive(.segment(segment))
                    }
                }
                group.addTask {
                    // SpeechAnalyzer streams the complete file and adapts its audio format.
                    let file = try AVAudioFile(forReading: url)
                    _ = try await analyzer.analyzeSequence(from: file)
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                }
                do { while let _ = try await group.next() {} }
                catch { group.cancelAll(); await analyzer.cancelAndFinishNow(); throw error }
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
        try Task.checkCancellation()
    }
}
enum LocalSpeechError: LocalizedError {
    case unavailable, assets, changedAudio
    var errorDescription: String? {
        switch self {
        case .unavailable: String(localized: "La transcription dans cette langue n’est pas disponible sur cet appareil. Essayez sur un autre appareil compatible ; votre audio reste conservé.")
        case .assets: String(localized: "Le modèle de reconnaissance vocale n’a pas pu être réservé. Vérifiez l’espace disponible puis réessayez.")
        case .changedAudio: String(localized: "L’audio ne correspond plus au fichier finalisé. Aucun texte existant n’a été remplacé.")
        }
    }
}
