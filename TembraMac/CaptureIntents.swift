import AppIntents

/// Mac counterpart of the iPhone Action button: available in Shortcuts and Spotlight, where
/// a global keyboard shortcut can be assigned to it.
struct ToggleRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Démarrer ou arrêter l’enregistrement"
    static let description = IntentDescription("Démarre une séance Tembra sur ce Mac, ou termine celle en cours.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let capture = MacAppModel.shared.capture
        let wasRecording = capture.current != nil
        try await capture.toggle()
        let dialog: LocalizedStringResource = wasRecording ? "Séance terminée et enregistrée." : "Enregistrement Tembra démarré."
        return .result(dialog: IntentDialog(dialog))
    }
}

struct TembraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleRecordingIntent(),
            phrases: ["Enregistrer une séance avec \(.applicationName)", "Démarrer ou arrêter \(.applicationName)"],
            shortTitle: "Enregistrer / arrêter",
            systemImageName: "mic.fill"
        )
    }
}
