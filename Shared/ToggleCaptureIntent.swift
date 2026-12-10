import AppIntents
import Foundation
import OSLog
// Recording and starting its visible activity require both system privileges.
struct ToggleCaptureIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Démarrer ou arrêter Tembra"
    static let description = IntentDescription("Ouvre Tembra et démarre ou termine une séance. L’appareil doit être déverrouillé pour démarrer le microphone.")
    static let openAppWhenRun: Bool = false
    // iOS blocks starting a general microphone session while an app is in the
    // background. Running in the foreground gives the user the required
    // privacy-visible transition and makes the Action button reliable.
    static let supportedModes: IntentModes = [.foreground(.immediate)]
    @available(iOS 27.0, *)
    static let allowedExecutionTargets: IntentExecutionTargets = [.main]
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    private func unavailableInExtension() throws { throw CaptureLaunchError() }
    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        do {
            try await CaptureController.shared.toggle()
            AppEnvironment.defaults.removeObject(forKey: "lastCaptureControlError")
        } catch {
            let system = error as NSError
            let message = "\(error.localizedDescription) [\(system.domain) · \(system.code)]"
            AppEnvironment.defaults.set(message, forKey: "lastCaptureControlError")
            CaptureController.shared.errorMessage = message
            // The system log is readable from a Mac and in sysdiagnoses: the code says enough,
            // the sentence stays out of it.
            Logger(subsystem: "ch.joey.tembra", category: "CaptureControl")
                .error("Échec du contrôle [\(system.domain, privacy: .public) · \(system.code, privacy: .public)] : \(error.localizedDescription, privacy: .private)")
            throw error
        }
        #else
        try unavailableInExtension()
        #endif
        return .result()
    }
}

/// The stop button of the recording indicator. It can only end a capture: pressed twice, or
/// once the session is already closed, it never starts a new recording behind a locked screen.
struct StopCaptureIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Terminer la séance"
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed
    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await CaptureController.shared.finish()
        #endif
        return .result()
    }
}

private struct CaptureLaunchError: LocalizedError {
    var errorDescription: String? { String(localized: "Ouvrez Tembra une première fois pour préparer la capture, puis réessayez.") }
}
