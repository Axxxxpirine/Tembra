import GoogleMobileAds
import StoreKit
import SwiftUI

/// Full-width banner at the bottom of a screen, capped at `maxHeight` so it stays discreet.
/// Hidden during a capture, after the purchase, and until the consent flow allows ads.
struct AdBannerSlot: View {
    static let maxHeight: CGFloat = 60
    @Environment(AdsController.self) private var ads
    @Environment(CaptureController.self) private var capture
    @State private var width: CGFloat = 0
    @State private var height: CGFloat = 0

    var body: some View {
        if ads.showsBanner, capture.current == nil, let unitID = AdsController.bannerUnitID {
            // Measure the available width first, then request an ad of exactly that width and at most
            // `maxHeight` tall. The slot takes no room until an ad arrives, then the ad's real height.
            ZStack {
                if width > 0 {
                    BannerContainer(unitID: unitID, size: inlineAdaptiveBanner(width: width, maxHeight: Self.maxHeight)) {
                        height = min($0, Self.maxHeight)
                    }
                    .frame(width: width, height: height)
                    .clipped()
                }
            }
            .frame(maxWidth: .infinity)
            .background(.bar)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Publicité")
        }
    }
}

/// Centres the banner and clips anything beyond it. The banner is only loaded once it is on
/// screen and knows the view controller that will present what a tap on the ad opens.
private final class BannerHost: UIView {
    let banner: BannerView
    private var loaded = false

    init(banner: BannerView) {
        self.banner = banner
        super.init(frame: .zero)
        clipsToBounds = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(banner)
        NSLayoutConstraint.activate([
            banner.centerXAnchor.constraint(equalTo: centerXAnchor),
            banner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard let window else { return }
        var responder: UIResponder? = next
        while let current = responder, !(current is UIViewController) { responder = current.next }
        banner.rootViewController = (responder as? UIViewController) ?? window.rootViewController
        if !loaded { loaded = true; banner.load(Request()) }
    }

    func reload() { if loaded { banner.load(Request()) } }
}

/// UIKit container of the banner; reports the loaded ad's height.
private struct BannerContainer: UIViewRepresentable {
    let unitID: String
    let size: AdSize
    let onHeight: (CGFloat) -> Void

    func makeUIView(context: Context) -> BannerHost {
        let banner = BannerView(adSize: size)
        banner.adUnitID = unitID
        banner.delegate = context.coordinator
        context.coordinator.requested = size
        return BannerHost(banner: banner)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onHeight: onHeight) }

    final class Coordinator: NSObject, BannerViewDelegate {
        var requested: AdSize?
        var onHeight: (CGFloat) -> Void
        init(onHeight: @escaping (CGFloat) -> Void) { self.onHeight = onHeight }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            // Inline adaptive ads report their real size once loaded.
            let height = bannerView.adSize.size.height
            onHeight(height > 0 ? height : AdSizeBanner.size.height)
            #if DEBUG
            print("[Tembra Ads] bannière reçue \(bannerView.adSize.size)")
            #endif
        }
        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            onHeight(0)
            #if DEBUG
            print("[Tembra Ads] bannière refusée : \(error.localizedDescription)")
            #endif
        }
    }

    func updateUIView(_ host: BannerHost, context: Context) {
        // The closure of the current rendering, not the one captured when the banner was made.
        context.coordinator.onHeight = onHeight
        // Compare with the size last requested: the banner's own adSize changes to the served size.
        guard let requested = context.coordinator.requested,
              !isAdSizeEqualToSize(size1: requested, size2: size) else { return }
        context.coordinator.requested = size
        host.banner.adSize = size
        host.reload()
    }
}

/// Settings section: buy or restore the ad removal, and change the advertising consent.
struct RemoveAdsSection: View {
    @Environment(AdsController.self) private var ads
    @Environment(\.purchase) private var purchase

    var body: some View {
        Section {
            if ads.adsRemoved {
                Label("Publicité supprimée. Merci pour votre soutien !", systemImage: "checkmark.seal.fill")
            } else {
                Button {
                    Task { await ads.purchase(using: purchase) }
                } label: {
                    LabeledContent {
                        if ads.purchasing { ProgressView() } else { Text(ads.product?.displayPrice ?? "…") }
                    } label: {
                        Label("Supprimer la publicité", systemImage: "rectangle.badge.xmark")
                    }
                }
                .disabled(ads.product == nil || ads.purchasing)
                .accessibilityIdentifier("ads.remove")
            }
            Button("Restaurer mes achats", systemImage: "arrow.clockwise") { Task { await ads.restore() } }
                .disabled(ads.purchasing)
            if ads.privacyOptionsRequired, !ads.adsRemoved {
                Button("Choix de confidentialité publicitaire", systemImage: "hand.raised") {
                    Task { await ads.presentPrivacyOptions() }
                }
            }
            if let message = ads.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Publicité")
        } footer: {
            Text("Un achat unique retire définitivement le bandeau publicitaire, sur tous vos iPhone utilisant le même identifiant Apple. Aucune publicité n’apparaît pendant un enregistrement. Vos séances, transcriptions et comptes rendus ne sont jamais transmis à la régie publicitaire.")
        }
        .task { await ads.refresh() }
    }
}
