import WidgetKit
import SwiftUI
import ActivityKit

@main struct TembraWidgets: WidgetBundle {
    var body: some Widget { CaptureControl(); CaptureLiveActivity() }
}
struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "ch.joey.tembra.capture") {
            ControlWidgetButton(action: ToggleCaptureIntent()) {
                Label("Enregistrer / arrêter", systemImage: "mic.fill")
            }
        }
        .displayName("Tembra")
        .description("Démarrer ou terminer une séance.")
    }
}
struct CaptureLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CaptureActivity.self) { context in
            HStack(spacing: 16) {
                Image(systemName: context.state.paused ? "pause.fill" : "mic.fill").foregroundStyle(.red)
                VStack(alignment: .leading) {
                    Text(verbatim: "Tembra").font(.headline)
                    Text(context.state.paused ? "Capture en pause" : "Enregistrement en cours").font(.subheadline)
                }
                Spacer()
                Button(intent: StopCaptureIntent()) { Image(systemName: "stop.fill").padding(8) }
                    .accessibilityLabel("Terminer la séance")
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label("Tembra", systemImage: "mic.fill") }
                DynamicIslandExpandedRegion(.trailing) {
                    Button(intent: StopCaptureIntent()) { Label("Arrêter", systemImage: "stop.fill") }
                }
                DynamicIslandExpandedRegion(.bottom) { Text(context.state.paused ? "En pause" : "Enregistrement en cours") }
            } compactLeading: { Image(systemName: "mic.fill").foregroundStyle(.red) }
              compactTrailing: { Image(systemName: context.state.paused ? "pause.fill" : "record.circle").foregroundStyle(.red) }
              minimal: { Image(systemName: "mic.fill").foregroundStyle(.red) }
        }
    }
}
