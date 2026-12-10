import SwiftUI

extension Color {
    /// Label colour on prominent accent buttons: light in light mode, dark in dark mode.
    static var onAccent: Color {
        #if os(macOS)
        Color(nsColor: .textBackgroundColor)
        #else
        Color(.systemBackground)
        #endif
    }
}

extension View {
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Advertising banner at the bottom of an iPhone screen; the Mac app has no ads.
    @ViewBuilder func adBanner() -> some View {
        #if os(iOS)
        safeAreaInset(edge: .bottom, spacing: 0) { AdBannerSlot() }
        #else
        self
        #endif
    }

    /// Mac sheets have no intrinsic size; iPhone sheets fill the screen.
    func sheetFrame(width: CGFloat = 520, height: CGFloat = 420) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }
}

/// A job started on another device keeps running there; this one only displays it.
func runsElsewhere(_ deviceID: String?) -> Bool {
    deviceID != nil && deviceID != AppEnvironment.deviceID
}
