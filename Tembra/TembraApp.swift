import SwiftUI
import UIKit

/// A window above everything the app presents. A cover placed in the view tree hides the
/// library but not the sheets presented over it (settings, a correction, an export): only a
/// window of a higher level hides those too, in the app switcher as well as while locked.
@MainActor @Observable final class PrivacyShield {
    /// True while the app is not in front: the cover then shows the name only.
    var inactive = false
    @ObservationIgnored private var window: UIWindow?

    func update(visible: Bool, locked: Bool, cover: () -> AnyView) {
        guard visible else { window?.isHidden = true; return }
        if window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let next = UIWindow(windowScene: scene)
            next.windowLevel = .alert + 1
            next.rootViewController = UIHostingController(rootView: cover())
            window = next
        }
        guard let window else { return }
        if locked, window.isHidden {
            // The keyboard lives above every window: close it with what it was typing into.
            for other in window.windowScene?.windows ?? [] where other !== window { other.endEditing(true) }
        }
        window.isHidden = false
    }
}

/// What is shown instead of the sessions: the name while the app is leaving the screen, the
/// unlock button while it is locked.
struct PrivacyCover: View {
    let shield: PrivacyShield
    @Environment(AccessLock.self) private var access
    @Environment(CaptureController.self) private var capture
    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if shield.inactive || access.canRead {
                Label("Tembra", systemImage: "waveform").font(.title.bold())
            } else {
                VStack(spacing: 24) {
                    Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Vos séances, à l’abri.").font(.title2.bold())
                    Button("Déverrouiller") { Task { _ = await access.authenticate() } }
                        .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground)).disabled(access.authenticating)
                    if let message = access.message { Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    if capture.current != nil {
                        Button("Terminer l’enregistrement", role: .destructive) { Task { await capture.finish() } }
                    }
                }.padding(32)
            }
        }
    }
}

@main struct TembraApp: App {
    @State private var capture = CaptureController.shared
    @State private var transcription = TranscriptionController()
    @State private var diarization = DiarizationController()
    @State private var cloudBackup = CloudBackupController()
    @State private var access = AccessLock()
    @State private var ads = AdsController()
    @State private var shield = PrivacyShield()
    @Environment(\.scenePhase) private var phase
    private var covered: Bool { !access.canRead || phase != .active }
    var body: some Scene {
        WindowGroup {
            ZStack {
                // Stays mounted while locked: unlocking returns to the same screen, and a job or
                // a playback started there is not torn down with the view.
                LibraryView()
                    .allowsHitTesting(!covered)
                    .accessibilityHidden(covered)
                if covered { PrivacyCover(shield: shield) }
            }
            .environment(capture).environment(access).environment(transcription).environment(diarization).environment(cloudBackup).environment(ads)
            .task { await ads.refresh() }
            .task {
                await capture.waitUntilLoaded()
                AppEnvironment.seedTranscriptFixture(capture: capture)
                DemoContent.seed(capture: capture)
                cloudBackup.start(capture: capture) { [capture, transcription, diarization] in
                    Set([capture.current?.id, transcription.activeSessionID, diarization.activeSessionID].compactMap { $0 })
                }
            }
            .defaultAppStorage(AppEnvironment.defaults)
            .tint(Color("AccentColor"))
            .onChange(of: phase, initial: true) { _, new in
                shield.inactive = new != .active
                if new == .background {
                    access.lock()
                    transcription.cancel(background: true)
                    diarization.cancel(background: true)
                } else if new == .active {
                    access.refresh()
                    Task {
                        await cloudBackup.syncNow(capture: capture)
                        cloudBackup.scheduleBackup(capture: capture, delay: .seconds(1))
                    }
                }
            }
            .onChange(of: covered, initial: true) { _, hidden in
                shield.update(visible: hidden, locked: !access.canRead) {
                    AnyView(PrivacyCover(shield: shield).environment(access).environment(capture).tint(Color("AccentColor")))
                }
            }
            // Only what this iPhone changed has to be sent: sessions received from iCloud do not
            // raise the counter, and no whole-library comparison runs on every edit.
            .onChange(of: capture.localChangeCounter) { _, _ in
                cloudBackup.scheduleBackup(capture: capture)
            }
            .alert("Tembra", isPresented: Binding(get: { capture.errorMessage != nil && access.canRead }, set: { if !$0 { capture.errorMessage = nil } })) {
                Button("Compris", role: .cancel) { capture.errorMessage = nil }
            } message: { Text(capture.errorMessage ?? "") }
        }
    }
}
