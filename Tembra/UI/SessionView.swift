import SwiftUI
struct SessionView: View {
    let id: UUID
    @Environment(CaptureController.self) private var capture
    @Environment(TranscriptionController.self) private var transcription
    @Environment(DiarizationController.self) private var diarization
    @Environment(CloudBackupController.self) private var cloudBackup
    @Environment(\.dismiss) private var dismiss
    @State private var player = AudioPlayer()
    @State private var title = ""
    @State private var renaming = false
    @State private var deleting = false
    /// Whether iCloud holds this exact session with its audio, checked when deletion is asked.
    @State private var recoverable = false
    /// The audio file, once it is known to exist. Looked up when the session changes, not on
    /// every rendering: the position of the player alone redraws this screen five times a second.
    @State private var exportableAudio: URL?
    private var session: Session? { capture.sessions.first { $0.id == id } }
    var body: some View {
        Group {
            if let session {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(session.title).font(.title2.bold()).textSelection(.enabled)
                            Text(session.createdAt, format: .dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
                                .font(.subheadline).foregroundStyle(.secondary)
                            Label(session.recordedOn.map { String(localized: "\(session.state.label) · enregistrée sur \($0)", comment: "Session state, then the device (iPhone or Mac) the session was recorded on") } ?? session.state.label, systemImage: session.state == .saved ? "checkmark.circle" : "exclamationmark.triangle")
                                .font(.subheadline)
                        }.padding(.vertical, 8)
                        if let note = session.note { Text(note).foregroundStyle(.secondary) }
                    }
                    Section("Audio original") {
                        HStack(spacing: 18) {
                            Button(player.playing ? "Pause" : "Écouter", systemImage: player.playing ? "pause.fill" : "play.fill") {
                                if let url = capture.store?.audioURL(session) { Task { await player.toggle(url: url) } }
                            }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).controlSize(.large).disabled(capture.current != nil || player.preparing).accessibilityIdentifier("player.toggle")
                            Spacer()
                            Text(TextExport.timestamp(player.playing || player.position > 0 ? player.position : session.duration)).monospacedDigit()
                        }.padding(.vertical, 8)
                        Slider(value: Binding(get: { player.position }, set: { player.seek($0) }), in: 0...max(session.duration, 0.1))
                            .accessibilityLabel("Position de lecture").accessibilityIdentifier("player.position")
                        if let error = player.error { Text(error).foregroundStyle(.red) }
                        if capture.current != nil { Text("Terminez la capture en cours avant d’écouter une séance.").font(.footnote) }
                        if let url = exportableAudio {
                            ShareLink(item: url) { Label("Exporter l’audio (.caf)", systemImage: "square.and.arrow.up") }.accessibilityIdentifier("audio.export")
                        }
                    }
                    #if os(macOS)
                    MacAnalysisSection(session: session)
                    #else
                    if let analysis = session.currentAnalysis {
                        // Reports are written on the Mac and arrive through iCloud.
                        Section("Compte rendu") {
                            NavigationLink { AnalysisView(id: session.id) } label: {
                                Label("Relire le compte rendu", systemImage: "text.alignleft")
                            }
                            if session.analysisNeedsReview {
                                Text("La transcription sélectionnée a changé : compte rendu à vérifier.")
                                    .font(.footnote).foregroundStyle(.orange)
                            }
                            Text("Version créée le \(analysis.createdAt.formatted(date: .numeric, time: .shortened))")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    #endif
                    TranscriptionSection(session: session)
                    SpeakerDiarizationSection(session: session)
                    Section {
                        Button("Supprimer la séance", role: .destructive) {
                            Task {
                                recoverable = await cloudBackup.isRecoverable(session)
                                deleting = true
                            }
                        }
                            .accessibilityIdentifier("session.delete")
                            .disabled(transcription.activeSessionID == id || diarization.activeSessionID == id || capture.reservedIDs.contains(id))
                    } footer: {
                        #if os(macOS)
                        Text("Choisissez si la suppression concerne ce Mac seulement, ou toutes vos copies : iCloud et vos autres appareils.")
                        #else
                        Text("Choisissez si la suppression concerne cet iPhone seulement, ou toutes vos copies : iCloud et vos autres appareils.")
                        #endif
                    }
                }
                .toolbar { Button("Renommer", systemImage: "pencil") { title = session.title; renaming = true }.accessibilityIdentifier("session.rename") }
                .alert("Renommer la séance", isPresented: $renaming) {
                    TextField("Titre", text: $title)
                    Button("Annuler", role: .cancel) {}
                    Button("Enregistrer") { do { try capture.rename(session, title: title) } catch { capture.errorMessage = error.localizedDescription } }
                }
                .confirmationDialog("Où supprimer cette séance ?", isPresented: $deleting, titleVisibility: .visible) {
                    Button(deleteLocallyTitle, role: .destructive) {
                        player.stop()
                        do { try cloudBackup.deleteLocally(session, capture: capture); dismiss() } catch { capture.errorMessage = error.localizedDescription }
                    }
                    Button("Supprimer partout (iCloud et autres appareils)", role: .destructive) {
                        player.stop()
                        Task {
                            do { try await cloudBackup.deleteEverywhere(session, capture: capture); dismiss() }
                            catch { capture.errorMessage = error.localizedDescription }
                        }
                    }
                    Button("Annuler", role: .cancel) {}
                } message: {
                    if recoverable {
                        Text("Les exports effectués ailleurs restent conservés. Si iCloud est indisponible, la demande de suppression sera reprise plus tard. Une séance supprimée d’ici seulement reste dans iCloud et se récupère avec « Restaurer depuis iCloud ».")
                    } else if cloudBackup.enabled && cloudBackup.phase == .ready && !cloudBackup.hasPendingChanges {
                        Text("Les exports effectués ailleurs restent conservés. Attention : cette version de la séance n’est pas dans iCloud, par exemple parce que son audio manque ou qu’elle a changé depuis la dernière copie. Supprimer d’ici seulement peut être définitif.")
                    } else {
                        Text("Les exports effectués ailleurs restent conservés. Si iCloud est indisponible, la demande de suppression sera reprise plus tard. Attention : la copie iCloud n’est pas confirmée à jour (\(cloudBackup.phase.label)). Supprimer d’ici seulement peut être définitif.")
                    }
                }
            } else { ContentUnavailableView("Séance indisponible", systemImage: "doc.questionmark") }
        }
        .navigationTitle("Séance").inlineNavigationTitle()
        .adBanner()
        .task(id: session?.audioSHA256) {
            let url = session.flatMap { capture.store?.audioURL($0) }
            exportableAudio = url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        .onDisappear { player.stop() }
        .onChange(of: capture.current?.id) { _, value in if value != nil { player.stop() } }
    }

    private var deleteLocallyTitle: LocalizedStringKey {
        #if os(macOS)
        return "Supprimer de ce Mac seulement"
        #else
        return "Supprimer de cet iPhone seulement"
        #endif
    }
}

struct SpeakerDiarizationSection: View {
    let session: Session
    @Environment(CaptureController.self) private var capture
    @Environment(TranscriptionController.self) private var transcription
    @Environment(DiarizationController.self) private var diarization

    private var attributedSpeakerCount: Int {
        Set(session.currentTranscript?.segments.compactMap(\.speakerID) ?? []).count
    }

    var body: some View {
        Section("Intervenants") {
            if attributedSpeakerCount > 0 {
                Label(
                    "\(attributedSpeakerCount) intervenants dans la version sélectionnée",
                    systemImage: "person.2.wave.2"
                )
            }
            if let job = session.latestDiarizationJob {
                Label(job.stage.isActive && runsElsewhere(job.deviceID) ? String(localized: "Détection sur un autre appareil") : job.stage.label,
                      systemImage: job.stage == .completed ? "checkmark.circle" : "waveform.badge.person.crop")
                if let message = job.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if job.stage.isActive {
                    if job.stage == .processing {
                        ProgressView(value: diarization.activeSessionID == session.id ? diarization.progress : job.progress)
                    } else {
                        ProgressView()
                    }
                    if runsElsewhere(job.deviceID) {
                        Text("Détection en cours sur un autre appareil. Le résultat arrivera ici par iCloud.").font(.footnote)
                    } else {
                        Text("Gardez Tembra ouvert pendant le traitement. L’audio et la transcription restent conservés.")
                            .font(.footnote)
                        Button("Annuler la détection", role: .cancel) { diarization.cancel() }
                    }
                }
            }
            if session.currentTranscript == nil {
                Text("Une transcription terminée est nécessaire pour associer les passages aux intervenants.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if session.latestDiarizationJob?.stage.isActive != true {
                Group {
                    #if os(macOS)
                    Text("Le premier lancement télécharge environ 25 Mo de modèles. L’analyse s’effectue ensuite localement sur ce Mac.")
                    #else
                    Text("Le premier lancement télécharge environ 25 Mo de modèles. L’analyse s’effectue ensuite localement sur cet iPhone.")
                    #endif
                }
                .font(.footnote).foregroundStyle(.secondary)
                Button(
                    attributedSpeakerCount == 0 ? "Distinguer les voix" : "Relancer la détection des voix",
                    systemImage: "person.2.wave.2"
                ) {
                    diarization.start(session.id, capture: capture)
                }
                .disabled(
                    diarization.activeSessionID != nil || transcription.activeSessionID != nil || capture.current != nil ||
                        !capture.reservedIDs.isEmpty
                )
                .accessibilityIdentifier("diarization.start")
            }
        }
    }
}
