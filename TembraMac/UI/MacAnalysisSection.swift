import SwiftUI

struct MacAnalysisSection: View {
    let session: Session
    @Environment(CaptureController.self) private var capture
    @Environment(TranscriptionController.self) private var transcription
    @Environment(DiarizationController.self) private var diarization
    @Environment(ChatGPTService.self) private var chatGPT
    @Environment(AnalysisPipeline.self) private var pipeline
    @AppStorage("analysisDistinguishVoices") private var distinguishVoices = true
    @State private var confirming = false

    private var running: Bool { pipeline.activeSessionID == session.id }
    private var attributed: Bool { session.currentTranscript?.segments.contains { $0.speakerID != nil } == true }
    private var foreignJob: Bool {
        (session.latestTranscriptionJob.map { $0.stage.isActive && runsElsewhere($0.deviceID) } ?? false) ||
            (session.latestDiarizationJob.map { $0.stage.isActive && runsElsewhere($0.deviceID) } ?? false)
    }

    var body: some View {
        Section("Compte rendu") {
            if let analysis = session.currentAnalysis {
                NavigationLink { AnalysisView(id: session.id) } label: {
                    Label("Relire le compte rendu", systemImage: "text.alignleft")
                }
                if session.analysisNeedsReview {
                    Text("La transcription sélectionnée a changé : compte rendu à vérifier ou à refaire.")
                        .font(.footnote).foregroundStyle(.orange)
                }
                Text("Version du \(analysis.createdAt.formatted(date: .numeric, time: .shortened)) · \(analysis.provider)")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            if running {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(chatGPT.step ?? pipeline.step ?? String(localized: "Analyse en cours…"))
                    if chatGPT.receivedCharacters > 0 {
                        Text("· \(chatGPT.receivedCharacters) caractères reçus").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Button("Arrêter l’analyse", role: .cancel) { pipeline.cancel(transcription: transcription, diarization: diarization) }
            } else {
                if !chatGPT.connected {
                    Label("Connectez ChatGPT dans Réglages pour obtenir le compte rendu.", systemImage: "person.crop.circle.badge.exclamationmark")
                        .foregroundStyle(.secondary)
                    SettingsLink { Text("Ouvrir les Réglages…") }
                } else if chatGPT.models.isEmpty {
                    Label("Aucun modèle ChatGPT n’est disponible pour le moment. Rechargez la liste, ou reconnectez-vous dans Réglages.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Button("Recharger les modèles") { Task { await chatGPT.reloadAccount() } }.disabled(chatGPT.connecting)
                }
                if !attributed {
                    Toggle("Distinguer les voix avant le compte rendu", isOn: $distinguishVoices)
                }
                Button(session.currentAnalysis == nil ? "Analyser" : "Refaire le compte rendu", systemImage: "sparkle") {
                    confirming = true
                }
                .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent)
                .disabled(!chatGPT.connected || chatGPT.selectedModel == nil || pipeline.activeSessionID != nil ||
                          transcription.activeSessionID != nil || diarization.activeSessionID != nil ||
                          capture.current != nil || capture.busy || foreignJob || session.duration <= 0)
                .accessibilityIdentifier("analysis.start")
                Text(plan).font(.footnote).foregroundStyle(.secondary)
            }

            if let outcome = pipeline.outcomes[session.id] {
                Label(outcome.message, systemImage: outcome.failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.footnote).foregroundStyle(outcome.failed ? Color.orange : Color.secondary)
            }
        }
        .confirmationDialog("Envoyer la transcription à ChatGPT ?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Analyser avec \(chatGPT.selectedModel?.name ?? "ChatGPT")") {
                pipeline.run(session.id, distinguishVoices: distinguishVoices && !attributed,
                             capture: capture, transcription: transcription, diarization: diarization)
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Sont envoyés : le titre « \(session.title) », la date et la durée de la séance, sa transcription sélectionnée avec les heures des passages, et les noms d’intervenants renseignés. L’audio reste sur ce Mac. Aucune autre séance n’est utilisée. La demande compte dans votre abonnement ChatGPT.")
        }
    }

    private var plan: String {
        var steps: [String] = []
        if session.currentTranscript == nil { steps.append(String(localized: "transcription sur ce Mac")) }
        if distinguishVoices && !attributed { steps.append(String(localized: "distinction des voix")) }
        steps.append(String(localized: "compte rendu par ChatGPT"))
        let list = steps.joined(separator: " → ")
        return String(localized: "Étapes : \(list). Vous relisez et corrigez ensuite chaque élément.")
    }
}

struct ChatGPTSettingsSection: View {
    @Environment(ChatGPTService.self) private var chatGPT
    @Environment(\.openURL) private var openURL

    var body: some View {
        @Bindable var chatGPT = chatGPT
        Section {
            if !chatGPT.engineAvailable {
                Label("Moteur introuvable", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(ChatGPTError.engineMissing.localizedDescription).font(.footnote)
                HStack {
                    Button("Télécharger ChatGPT") { openURL(URL(string: "https://chatgpt.com/download/")!) }
                    Button("Vérifier à nouveau") { Task { await chatGPT.recheckEngine() } }
                }
            } else if chatGPT.connected {
                LabeledContent("Compte", value: chatGPT.accountLabel ?? String(localized: "Connecté"))
                if !chatGPT.models.isEmpty {
                    Picker("Modèle", selection: $chatGPT.modelID) {
                        ForEach(chatGPT.models) { Text($0.name).tag($0.id) }
                    }
                    if let model = chatGPT.selectedModel, !model.efforts.isEmpty {
                        Picker("Réflexion", selection: $chatGPT.effort) {
                            ForEach(model.efforts, id: \.self) { Text(Self.effortLabel($0)).tag($0) }
                        }
                    }
                } else {
                    Text("Aucun modèle ChatGPT n’est disponible pour le moment.").font(.footnote).foregroundStyle(.orange)
                    Button("Recharger les modèles") { Task { await chatGPT.reloadAccount() } }.disabled(chatGPT.connecting)
                }
                Button("Se déconnecter") { Task { await chatGPT.logout() } }.disabled(chatGPT.isAnalyzing)
            } else if let url = chatGPT.loginURL {
                Text("Terminez la connexion dans votre navigateur, puis revenez dans Tembra.")
                HStack {
                    Button("Rouvrir la page de connexion") { openURL(url) }
                    Button("Annuler") { chatGPT.cancelLogin() }
                }
            } else {
                LabeledContent("Connexion", value: String(localized: "Non connecté"))
                Button(chatGPT.connecting ? "Connexion…" : "Connecter ChatGPT", systemImage: "person.crop.circle.badge.checkmark") {
                    Task {
                        await chatGPT.connect()
                        if let url = chatGPT.loginURL { openURL(url) }
                    }
                }
                .disabled(chatGPT.connecting)
            }
            if let error = chatGPT.error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: { Text(verbatim: "ChatGPT") } footer: {
            Text("Tembra utilise votre abonnement ChatGPT via le moteur officiel Codex installé avec l’app ChatGPT, dans un espace séparé de vos conversations et de Codex. Aucune clé API. Chaque analyse n’envoie que la séance choisie (titre, date, durée, transcription et noms d’intervenants), après votre confirmation ; aucun outil, fichier ni recherche web n’est accessible au modèle.")
        }
        // The ChatGPT app may have been installed since launch: look again whenever this shows.
        .task { await chatGPT.recheckEngine() }
    }

    private static func effortLabel(_ effort: String) -> String {
        switch effort {
        case "none": String(localized: "Aucune", comment: "Niveau de réflexion du modèle")
        case "minimal": String(localized: "Minimale", comment: "Niveau de réflexion du modèle")
        case "low": String(localized: "Faible", comment: "Niveau de réflexion du modèle")
        case "medium": String(localized: "Moyenne", comment: "Niveau de réflexion du modèle")
        case "high": String(localized: "Élevée", comment: "Niveau de réflexion du modèle")
        case "xhigh": String(localized: "Très élevée", comment: "Niveau de réflexion du modèle")
        default: effort
        }
    }
}
