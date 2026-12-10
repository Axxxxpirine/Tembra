import SwiftUI
#if os(iOS)
struct LibraryView: View {
    @Environment(CaptureController.self) private var capture
    @Environment(CloudBackupController.self) private var cloudBackup
    @Environment(AdsController.self) private var ads
    @Environment(AccessLock.self) private var access
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var settings = false
    @AppStorage("welcomeRead") private var welcomeRead = false
    private var results: [Session] { capture.sessions.filter { $0.matches(query) && $0.id != capture.current?.id } }
    /// Consent and tracking requests only appear over the readable library, in front, with the
    /// welcome read and no capture running.
    private var mayAskForAds: Bool { welcomeRead && capture.current == nil && access.canRead && phase == .active }
    var body: some View {
        NavigationStack {
            List {
                if !welcomeRead {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Soyez présent.\nGardez le fil.").font(.title2.weight(.semibold))
                            Text("Enregistrez avec l’accord des participants. L’audio reste sur vos appareils et dans votre iCloud, et tout le traitement se fait sur votre iPhone.")
                                .foregroundStyle(.secondary)
                            Button("J’ai compris") { welcomeRead = true }.padding(.vertical, 4).accessibilityIdentifier("welcome.dismiss")
                        }.padding(.vertical, 12)
                    }
                }
                if let warning = capture.libraryWarning {
                    Section { Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section {
                    if !capture.loaded {
                        // Read once at launch, off the main thread: "no session yet" would be wrong.
                        HStack(spacing: 12) { ProgressView(); Text("Chargement de vos séances…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity).padding(.vertical, 24).listRowBackground(Color.clear)
                    } else if results.isEmpty {
                        ContentUnavailableView(query.isEmpty ? (capture.current == nil ? "Votre première séance" : "Séance en cours") : "Aucune séance trouvée", systemImage: query.isEmpty ? "waveform" : "magnifyingglass", description: Text(query.isEmpty ? (capture.current == nil ? "Touchez Enregistrer. Vous pourrez retrouver et écouter votre échange à tout moment." : "Terminez la capture pour retrouver et écouter cette séance dans votre bibliothèque.") : "Essayez un autre titre ou un autre mot."))
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(results) { session in
                            NavigationLink(value: session.id) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(session.title).font(.headline).foregroundStyle(.primary)
                                    HStack {
                                        Text(session.createdAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                                        Spacer()
                                        Text(TextExport.timestamp(session.duration)).monospacedDigit()
                                    }.font(.subheadline).foregroundStyle(.secondary)
                                    HStack(spacing: 12) {
                                        Label(session.state.label, systemImage: session.state == .saved ? "checkmark.circle" : "exclamationmark.circle")
                                            .foregroundStyle(session.state == .saved ? Color.secondary : Color.orange)
                                        if session.currentAnalysis != nil {
                                            Label("Compte rendu", systemImage: "text.alignleft").foregroundStyle(.secondary)
                                        }
                                        if session.recordedOn == "Mac" {
                                            Label("Mac", systemImage: "laptopcomputer").foregroundStyle(.secondary)
                                        }
                                    }.font(.caption)
                                }.padding(.vertical, 8)
                            }.accessibilityIdentifier("session.\(session.id.uuidString)")
                        }
                    }
                } header: { if !results.isEmpty { Text("Séances · \(results.count)") } }
            }
            .navigationTitle("Séances")
            .searchable(text: $query, prompt: "Rechercher dans vos séances")
            .refreshable { await cloudBackup.syncNow(capture: capture) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Réglages", systemImage: "gearshape") { settings = true }.accessibilityIdentifier("settings.open")
                }
            }
            .navigationDestination(for: UUID.self) { id in SessionView(id: id) }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    CaptureBar()
                    AdBannerSlot()
                }
            }
            .task(id: mayAskForAds) {
                if mayAskForAds { await ads.prepareAds() }
            }
            .sheet(isPresented: $settings) { SettingsView() }
        }
    }
}
#endif
struct CaptureBar: View {
    @Environment(CaptureController.self) private var capture
    var body: some View {
        VStack(spacing: 12) {
            if let session = capture.current {
                HStack {
                    Label(session.state.label, systemImage: session.state == .paused ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(session.state == .paused ? Color.secondary : Color.red)
                    Spacer()
                    Text(TextExport.timestamp(capture.elapsed)).font(.title3.monospacedDigit().bold())
                }
                HStack(spacing: 16) {
                    Button(session.state == .paused ? "Reprendre" : "Pause", systemImage: session.state == .paused ? "play.fill" : "pause.fill") {
                        Task { await capture.pauseOrResume() }
                    }.buttonStyle(.bordered).controlSize(.large).accessibilityIdentifier("capture.pauseResume")
                    Button("Terminer", systemImage: "stop.fill", role: .destructive) { Task { await capture.finish() } }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).controlSize(.large).accessibilityIdentifier("capture.stop")
                }
            } else {
                Button {
                    Task { do { try await capture.toggle() } catch { capture.errorMessage = error.localizedDescription } }
                } label: {
                    Label(capture.busy ? "Préparation…" : "Enregistrer une séance", systemImage: "mic.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8)
                }.buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).controlSize(.large).accessibilityIdentifier("capture.start")
            }
        }.disabled(capture.busy).padding().background(.bar)
    }
}
