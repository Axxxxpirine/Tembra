import SwiftUI

struct MacRootView: View {
    @Environment(CaptureController.self) private var capture
    @Environment(AccessLock.self) private var access
    var body: some View {
        Group {
            if access.canRead { MacLibraryView() }
            else {
                VStack(spacing: 24) {
                    Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Vos séances, à l’abri.").font(.title2.bold())
                    Button(AccessLock.unlockTitle) { Task { _ = await access.authenticate() } }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).controlSize(.large)
                        .disabled(access.authenticating)
                    if let message = access.message { Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    if capture.current != nil {
                        Button("Terminer l’enregistrement", role: .destructive) { Task { await capture.finish() } }
                    }
                }
                .padding(48)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .alert(Text(verbatim: "Tembra"), isPresented: Binding(get: { capture.errorMessage != nil && access.canRead }, set: { if !$0 { capture.errorMessage = nil } })) {
            Button("Compris", role: .cancel) { capture.errorMessage = nil }
        } message: { Text(capture.errorMessage ?? "") }
    }
}

struct MacLibraryView: View {
    @Environment(CaptureController.self) private var capture
    @Environment(CloudBackupController.self) private var cloudBackup
    @State private var selection: UUID?
    @State private var query = ""
    @AppStorage("welcomeRead") private var welcomeRead = false
    private var results: [Session] { capture.sessions.filter { $0.matches(query) && $0.id != capture.current?.id } }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if let warning = capture.libraryWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Section {
                    ForEach(results) { session in
                        SessionRow(session: session).tag(session.id)
                    }
                } header: { if !results.isEmpty { Text("Séances · \(results.count)") } }
            }
            .overlay {
                if !capture.loaded {
                    ProgressView("Chargement de vos séances…")
                } else if results.isEmpty {
                    ContentUnavailableView(
                        query.isEmpty ? (capture.current == nil ? "Aucune séance" : "Séance en cours") : "Aucune séance trouvée",
                        systemImage: query.isEmpty ? "waveform" : "magnifyingglass",
                        description: Text(query.isEmpty ? "Les séances de l’iPhone apparaissent ici par iCloud." : "Essayez un autre titre ou un autre mot.")
                    )
                }
            }
            .searchable(text: $query, placement: .sidebar, prompt: "Rechercher dans vos séances")
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Opaque, so the list no longer scrolls visibly under the iCloud status.
                VStack(spacing: 0) {
                    Divider()
                    SyncStatusLine()
                    CaptureBar()
                }
                .background(.bar)
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 420)
        } detail: {
            if let selection, capture.sessions.contains(where: { $0.id == selection }) {
                NavigationStack { SessionView(id: selection) }.id(selection)
            } else {
                welcome
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Synchroniser", systemImage: "arrow.triangle.2.circlepath.icloud") {
                    Task {
                        await cloudBackup.syncNow(capture: capture)
                        await cloudBackup.backupNow(capture: capture)
                    }
                }
                .help("Recevoir les séances de l’iPhone et envoyer celles de ce Mac")
                .disabled(!cloudBackup.enabled || cloudBackup.phase.isBusy)
            }
        }
        .onChange(of: capture.current?.id) { old, new in
            // A capture that just ended is opened, ready to be analysed.
            if new == nil, let old, capture.sessions.contains(where: { $0.id == old }) { selection = old }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Fixed vertically: in the split view the two-line title was otherwise cut to one line.
            Text("Soyez présent.\nGardez le fil.").font(.largeTitle.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Enregistrez avec votre iPhone en rendez-vous : la séance arrive ici par iCloud. Transcrivez, distinguez les voix et obtenez le compte rendu sur ce Mac ; le résultat revient sur l’iPhone.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Enregistrez avec l’accord des participants. L’analyse n’est jamais lancée sans vous.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !welcomeRead {
                Button("J’ai compris") { welcomeRead = true }
            }
        }
        .frame(maxWidth: 460)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SessionRow: View {
    let session: Session
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.title).font(.headline).lineLimit(2)
            HStack {
                Text(session.createdAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                Spacer()
                Text(TextExport.timestamp(session.duration)).monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                if let device = session.recordedOn {
                    Label(device, systemImage: device == "Mac" ? "laptopcomputer" : "iphone")
                }
                if session.state != .saved {
                    Label(session.state.label, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                if session.currentTranscript != nil { Label("Transcrite", systemImage: "text.quote") }
                if session.currentAnalysis != nil {
                    Label(session.analysisNeedsReview ? "Compte rendu à vérifier" : "Compte rendu",
                          systemImage: "text.alignleft")
                        .foregroundStyle(session.analysisNeedsReview ? Color.orange : Color.secondary)
                }
            }
            .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 4)
    }
}

struct SyncStatusLine: View {
    @Environment(CloudBackupController.self) private var cloudBackup
    var body: some View {
        if cloudBackup.enabled {
            HStack(spacing: 6) {
                if cloudBackup.phase.isBusy { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: cloudBackup.phase == .ready ? "checkmark.icloud" : "exclamationmark.icloud")
                        .foregroundStyle(cloudBackup.phase == .ready || cloudBackup.phase == .pendingUpload ? Color.secondary : Color.orange)
                }
                Text(status).lineLimit(2)
                Spacer()
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .help(cloudBackup.message ?? cloudBackup.syncMessage ?? "")
        }
    }

    private var status: String {
        if cloudBackup.waitingForAudio > 0 {
            return String(localized: "iCloud · \(cloudBackup.waitingForAudio) audios en cours de téléchargement")
        }
        if cloudBackup.phase == .ready, let date = cloudBackup.lastSyncAt {
            return String(localized: "iCloud · à jour, \(date.formatted(date: .omitted, time: .shortened))")
        }
        return "iCloud · \(cloudBackup.phase.label)"
    }
}
