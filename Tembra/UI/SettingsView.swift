import SwiftUI
struct SettingsView: View {
    @Environment(TranscriptionController.self) private var transcription
    @Environment(AccessLock.self) private var access
    @Environment(CaptureController.self) private var capture
    @Environment(CloudBackupController.self) private var cloudBackup
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lastCaptureControlError", store: AppEnvironment.defaults) private var controlError = ""
    @State private var showingLicenses = false
    var body: some View {
        #if os(macOS)
        form.formStyle(.grouped).frame(minWidth: 560, minHeight: 620)
        #else
        NavigationStack {
            form
                .navigationTitle("Réglages").inlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } } }
        }
        #endif
    }

    private var form: some View {
        Form {
            Section {
                Toggle("Protéger avec \(AccessLock.method)", isOn: Binding(get: { access.enabled }, set: { value in Task { await access.setEnabled(value) } }))
                    .disabled(access.authenticating)
                if let message = access.message { Text(message).foregroundStyle(.secondary) }
            } header: { Text("Confidentialité") } footer: {
                #if os(macOS)
                Text("Touch ID ou le mot de passe du Mac protège l’accès aux séances. Tembra se reverrouille quand le Mac se verrouille ou se met en veille, sans arrêter la capture.")
                #else
                Text("Face ID ou le code de l’iPhone protège l’accès aux séances. Tembra se reverrouille en arrière-plan, sans arrêter la capture.")
                #endif
            }
            Section("Capture rapide") {
                #if os(macOS)
                Label("Barre des menus et ⇧⌘R", systemImage: "menubar.rectangle")
                Text("L’icône Tembra de la barre des menus démarre et termine une séance depuis n’importe quelle app. Le raccourci ⇧⌘R fait de même quand Tembra est au premier plan.")
                Text("Pour un raccourci clavier global, ouvrez l’app Raccourcis, cherchez l’action Tembra « Démarrer ou arrêter l’enregistrement » et attribuez-lui une combinaison de touches.")
                    .font(.footnote).foregroundStyle(.secondary)
                #else
                Label("Bouton Action", systemImage: "button.programmable")
                if !controlError.isEmpty {
                    LabeledContent("Dernière erreur du contrôle", value: controlError)
                }
                Text("Après avoir autorisé le microphone lors d’une première capture, ouvrez Réglages > Bouton Action > Commandes, puis cherchez Tembra. Choisissez Enregistrer / arrêter.")
                Text("Pour protéger le microphone, iOS demande le déverrouillage puis ouvre Tembra avant de démarrer. Un nouvel appui termine la séance. Aucun raccourci personnel n’est nécessaire.")
                    .font(.footnote).foregroundStyle(.secondary)
                #endif
            }
            Section {
                LabeledContent("Audio local", value: ByteCountFormatter.string(fromByteCount: capture.sessions.reduce(0) { $0 + $1.audioBytes }, countStyle: .file))
                Toggle("Synchronisation iCloud", isOn: Binding(
                    get: { cloudBackup.enabled },
                    set: { cloudBackup.setEnabled($0, capture: capture) }
                ))
                LabeledContent("État", value: cloudBackup.phase.label)
                if cloudBackup.enabled {
                    LabeledContent("Modifications en attente", value: cloudBackup.hasPendingChanges ? String(localized: "Oui") : String(localized: "Non"))
                }
                if cloudBackup.backupCount > 0 {
                    LabeledContent(
                        cloudBackup.phase == .ready ? "Séances dans iCloud" : "Séances préparées pour iCloud",
                        value: "\(cloudBackup.backupCount)"
                    )
                }
                if let date = cloudBackup.lastBackupAt {
                    LabeledContent("Dernier envoi vérifié") { Text(date, format: .dateTime.day().month().hour().minute()) }
                }
                if let date = cloudBackup.lastSyncAt {
                    LabeledContent("Dernière réception") { Text(date, format: .dateTime.day().month().hour().minute()) }
                }
                if cloudBackup.phase.isBusy { ProgressView() }
                if let message = cloudBackup.message {
                    Text(message).font(.footnote).foregroundStyle(cloudBackup.phase == .failed ? Color.red : Color.secondary)
                }
                if let syncMessage = cloudBackup.syncMessage {
                    Text(syncMessage).font(.footnote).foregroundStyle(.secondary)
                }
                if cloudBackup.pendingDeletionCount > 0 {
                    LabeledContent("Suppressions iCloud en attente", value: "\(cloudBackup.pendingDeletionCount)")
                    Button("Réessayer les suppressions iCloud", systemImage: "arrow.clockwise.icloud") {
                        Task { await cloudBackup.retryPendingDeletions() }
                    }
                    .disabled(cloudBackup.deletingBackups)
                }
                if let deletionMessage = cloudBackup.deletionMessage {
                    Text(deletionMessage).font(.footnote).foregroundStyle(.secondary)
                }
                Button("Synchroniser maintenant", systemImage: "arrow.triangle.2.circlepath.icloud") {
                    Task {
                        await cloudBackup.syncNow(capture: capture)
                        await cloudBackup.backupNow(capture: capture)
                    }
                }
                .disabled(!cloudBackup.enabled || cloudBackup.phase.isBusy || capture.current != nil)
                Button("Restaurer depuis iCloud", systemImage: "icloud.and.arrow.down") {
                    Task { await cloudBackup.restore(capture: capture) }
                }
                .disabled(!cloudBackup.enabled || cloudBackup.phase.isBusy || capture.current != nil)
            } header: { Text("Conservation et synchronisation") } footer: {
                #if os(macOS)
                Text("Vos séances se retrouvent sur chacun de vos appareils via votre iCloud, avec leurs transcriptions, noms des intervenants et comptes rendus. Chaque copie est contrôlée avant installation ; aucune séance n’est dupliquée. « Restaurer » réinstalle aussi les séances supprimées de ce Mac seulement.")
                #else
                Text("Vos séances se retrouvent sur chacun de vos appareils via votre iCloud, avec leurs transcriptions, noms des intervenants et comptes rendus. Chaque copie est contrôlée avant installation ; aucune séance n’est dupliquée. « Restaurer » réinstalle aussi les séances supprimées de cet iPhone seulement.")
                #endif
            }
            Section("Transcription locale") {
                Text(transcription.availability?.detail ?? String(localized: "Vérification en cours…"))
                Text("Lancement manuel depuis une séance. Gardez l’app ouverte pendant le traitement. Après la transcription, Tembra peut distinguer localement jusqu’à 4 voix.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.task { await transcription.refreshAvailability() }
            Section("Diarisation locale") {
                LabeledContent("Moteur", value: "FluidAudio 0.15.8")
                LabeledContent("Modèle", value: "Community-1")
                Group {
                    #if os(macOS)
                    Text("Le modèle est téléchargé au premier lancement de la détection, puis l’audio reste traité sur ce Mac.")
                    #else
                    Text("Le modèle est téléchargé au premier lancement de la détection, puis l’audio reste traité sur cet iPhone.")
                    #endif
                }
                .font(.footnote).foregroundStyle(.secondary)
                Link(destination: URL(string: "https://github.com/FluidInference/FluidAudio")!) { Text(verbatim: "FluidAudio · Apache 2.0") }
                Link(destination: URL(string: "https://huggingface.co/FluidInference/speaker-diarization-coreml")!) { Text(verbatim: "Community-1 · CC BY 4.0") }
                Text("Crédits modèle : pyannote.audio, WeSpeaker, BUT Speech@FIT et Fluid Inference.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            #if os(iOS)
            RemoveAdsSection()
            #endif
            #if os(macOS)
            ChatGPTSettingsSection()
            #endif
            Section("Aide") {
                Link("Assistance", destination: TembraLinks.support)
                Link("Politique de confidentialité", destination: TembraLinks.privacy)
                #if os(macOS)
                Link("Rechercher des mises à jour", destination: TembraLinks.macDownload)
                #endif
                Button("Licences des composants") { showingLicenses = true }
            }
            Section {
                let info = Bundle.main.infoDictionary
                Text(verbatim: "Tembra \(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? "")) · \(DeviceLabel.family)")
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .sheet(isPresented: $showingLicenses) { LicensesView() }
    }
}

/// The notices of the open source components, readable offline.
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: TembraLinks.thirdPartyNotices)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Licences des composants").inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Terminé") { dismiss() } } }
        }
        .sheetFrame(width: 640, height: 560)
    }
}
