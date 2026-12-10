import ActivityKit
import Foundation
struct CaptureActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var startedAt: Date
        var paused: Bool
    }
    var captureID: UUID
}
