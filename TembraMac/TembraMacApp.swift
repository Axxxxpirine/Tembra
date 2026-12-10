import SwiftUI
import AppKit

/// Controllers live for the whole process: the library window can be closed while the
/// menu bar keeps recording and synchronising.
@MainActor final class MacAppModel {
    static let shared = MacAppModel()
    let capture = CaptureController.shared
    let transcription = TranscriptionController()
    let diarization = DiarizationController()
    let cloudBackup = CloudBackupController()
    let access = AccessLock()
    let chatGPT: ChatGPTService
    let pipeline: AnalysisPipeline
    private var started = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        chatGPT = ChatGPTService()
        pipeline = AnalysisPipeline(chatGPT: chatGPT)
    }

    var busyIDs: Set<UUID> {
        Set([capture.current?.id, transcription.activeSessionID, diarization.activeSessionID, pipeline.activeSessionID].compactMap { $0 })
    }

    func start() {
        guard !started else { return }
        started = true
        Task {
            await capture.waitUntilLoaded()
            AppEnvironment.seedTranscriptFixture(capture: capture)
        }
        cloudBackup.start(capture: capture, busy: { [unowned self] in busyIDs }, every: .seconds(60))
        Task { await chatGPT.restore() }

        // Relock when the Mac locks or sleeps, like the iPhone app does in the background.
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.access.lock() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.access.lock() }
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.cloudBackup.syncNow(capture: self.capture) }
            }
        })
    }
}

final class TembraAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private var quitting = false

    /// Quitting during a capture finalises the audio first, exactly like pressing Terminer —
    /// also when the capture is only just starting or pausing — and lets the jobs that were
    /// just cancelled write where they stopped.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = MacAppModel.shared
            model.pipeline.cancel(transcription: model.transcription, diarization: model.diarization)
            // A sign-in left open in the browser must not keep the engine waiting after Tembra quits.
            if model.chatGPT.loginURL != nil { model.chatGPT.cancelLogin() }
            model.transcription.cancel(background: true)
            model.diarization.cancel(background: true)
            let working = { model.transcription.activeSessionID != nil || model.diarization.activeSessionID != nil || model.pipeline.activeSessionID != nil }
            guard model.capture.current != nil || model.capture.busy || working() else { return .terminateNow }
            guard !quitting else { return .terminateLater }
            quitting = true
            Task { @MainActor in
                // Waits for a command still running, then closes whatever capture is left.
                await model.capture.finish()
                // A job that ignores its cancellation must not keep the app from quitting.
                let deadline = ContinuousClock.now + .seconds(10)
                while working(), ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }
}

@main struct TembraMacApp: App {
    @NSApplicationDelegateAdaptor(TembraAppDelegate.self) private var delegate
    private let model = MacAppModel.shared

    init() {
        MacAppModel.shared.start()
    }

    var body: some Scene {
        Window("Tembra", id: "library") {
            MacRootView().tembraEnvironment(model)
        }
        .defaultSize(width: 1100, height: 760)
        .commands { TembraCommands(model: model) }

        Settings {
            MacSettingsRoot().tembraEnvironment(model)
        }

        MenuBarExtra {
            MenuBarContent().tembraEnvironment(model)
        } label: {
            MenuBarLabel().tembraEnvironment(model)
        }
    }
}

extension View {
    func tembraEnvironment(_ model: MacAppModel) -> some View {
        environment(model.capture).environment(model.access).environment(model.transcription)
            .environment(model.diarization).environment(model.cloudBackup)
            .environment(model.chatGPT).environment(model.pipeline)
            .defaultAppStorage(AppEnvironment.defaults)
            .tint(Color("AccentColor"))
    }
}

struct TembraCommands: Commands {
    let model: MacAppModel
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Rechercher des mises à jour…") { NSWorkspace.shared.open(TembraLinks.macDownload) }
        }
        CommandMenu("Séance") {
            CaptureMenuItems().tembraEnvironment(model)
            Divider()
            SyncMenuItem().tembraEnvironment(model)
        }
    }
}

/// Unavailable while Tembra is locked: its outcome is reported in the library.
struct SyncMenuItem: View {
    @Environment(CaptureController.self) private var capture
    @Environment(CloudBackupController.self) private var cloudBackup
    @Environment(AccessLock.self) private var access
    var body: some View {
        Button("Synchroniser avec iCloud") {
            Task {
                await cloudBackup.syncNow(capture: capture)
                await cloudBackup.backupNow(capture: capture)
            }
        }
        .keyboardShortcut("s", modifiers: [.command, .option])
        .disabled(!access.canRead || !cloudBackup.enabled)
    }
}

/// The settings show the account, the size of the library and the state of iCloud, and they
/// can switch the protection off: behind the lock like the library itself.
struct MacSettingsRoot: View {
    @Environment(AccessLock.self) private var access
    var body: some View {
        if access.canRead { SettingsView() }
        else {
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                Text("Vos séances, à l’abri.").font(.title2.bold())
                Button(AccessLock.unlockTitle) { Task { _ = await access.authenticate() } }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color.onAccent).controlSize(.large)
                    .disabled(access.authenticating)
                if let message = access.message { Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            }
            .padding(48)
            .frame(minWidth: 560, minHeight: 320)
        }
    }
}

/// Start, pause and finish commands shared by the menu bar and the Séance menu.
struct CaptureMenuItems: View {
    @Environment(CaptureController.self) private var capture
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        if let session = capture.current {
            Button("Terminer la séance (\(TextExport.timestamp(capture.elapsed)))", systemImage: "stop.fill") {
                Task { await capture.finish() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            Button(session.state == .paused ? "Reprendre" : "Mettre en pause", systemImage: session.state == .paused ? "play.fill" : "pause.fill") {
                Task { await capture.pauseOrResume() }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
        } else {
            Button("Enregistrer une séance", systemImage: "mic.fill") {
                Task {
                    do { try await capture.toggle() }
                    catch {
                        capture.errorMessage = error.localizedDescription
                        openWindow(id: "library")
                        // From the menu bar Tembra may be in the background: bring the alert forward.
                        NSApp.activate()
                    }
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(capture.busy)
        }
    }
}

struct MenuBarContent: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        CaptureMenuItems()
        Divider()
        Button("Ouvrir Tembra") {
            openWindow(id: "library")
            NSApp.activate()
        }
        SettingsLink { Text("Réglages…") }
        Divider()
        Button("Quitter Tembra") { NSApp.terminate(nil) }
    }
}

/// Always rendered, even with the library window closed: it also drives the backup after
/// every library change so recordings started from the menu bar reach iCloud.
struct MenuBarLabel: View {
    @Environment(CaptureController.self) private var capture
    @Environment(CloudBackupController.self) private var cloudBackup
    var body: some View {
        Group {
            if let session = capture.current {
                Label(TextExport.timestamp(capture.elapsed), systemImage: session.state == .paused ? "pause.circle.fill" : "record.circle.fill")
                    .labelStyle(.titleAndIcon)
            } else {
                Image(systemName: "waveform")
            }
        }
        .accessibilityLabel(capture.current == nil ? "Tembra" : "Tembra — enregistrement en cours")
        .onChange(of: capture.localChangeCounter) { _, _ in cloudBackup.scheduleBackup(capture: capture) }
    }
}
