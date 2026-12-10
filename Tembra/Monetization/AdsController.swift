import AppTrackingTransparency
import GoogleMobileAds
import StoreKit
import SwiftUI
import UserMessagingPlatform

/// Advertising banner and the one-time purchase that removes it (iPhone only).
/// Ads never appear during a capture, and session content is never shared with the ad network.
@MainActor @Observable final class AdsController {
    static let removeAdsProductID = "ch.joey.tembra.removeads"

    /// Ads stay off under UI automation, so tests see the same screens as before.
    static var enabled: Bool { AppEnvironment.testRunID == nil && bannerUnitID != nil }

    /// Set per build configuration in project.yml (Google test unit until the real one is filled in).
    static var bannerUnitID: String? {
        (Bundle.main.object(forInfoDictionaryKey: "TembraBannerAdUnitID") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    private(set) var adsRemoved: Bool
    private(set) var product: Product?
    private(set) var purchasing = false
    private(set) var canRequestAds = false
    private(set) var privacyOptionsRequired = false
    var message: String?

    @ObservationIgnored private var updates: Task<Void, Never>?
    /// True once Google's consent service has answered in this run; until then every return to
    /// the library asks again (a first launch without network must not switch ads off for good).
    @ObservationIgnored private var consentSettled = false
    @ObservationIgnored private var preparing = false
    /// False until the App Store has said whether the removal was bought: the stored copy is
    /// empty after a reinstallation, and a buyer must not be shown the consent form meanwhile.
    @ObservationIgnored private var entitlementKnown = false
    @ObservationIgnored private var adsStarted = false

    var showsBanner: Bool { Self.enabled && !adsRemoved && canRequestAds }

    init() {
        adsRemoved = AppEnvironment.defaults.bool(forKey: "adsRemoved")
        updates = Task { [weak self] in
            for await update in Transaction.updates { await self?.handle(update) }
        }
    }

    // MARK: Purchase

    /// Reads the App Store entitlement (works offline from StoreKit's local copy) and the product price.
    func refresh() async {
        await readEntitlement()
        if product == nil {
            do { product = try await Product.products(for: [Self.removeAdsProductID]).first }
            catch { message = String(localized: "Prix indisponible pour le moment. Vérifiez la connexion puis rouvrez les réglages.") }
        }
    }

    private func readEntitlement() async {
        var owned = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == Self.removeAdsProductID,
               transaction.revocationDate == nil { owned = true }
        }
        setRemoved(owned)
        entitlementKnown = true
    }

    func purchase(using action: PurchaseAction) async {
        guard let product else { return }
        purchasing = true
        defer { purchasing = false }
        message = nil
        do {
            switch try await action(product) {
            case .success(.verified(let transaction)):
                setRemoved(true)
                await transaction.finish()
            case .success(.unverified):
                message = String(localized: "L’App Store n’a pas pu vérifier cet achat.")
            case .pending:
                message = String(localized: "Achat en attente d’approbation.")
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func restore() async {
        purchasing = true
        defer { purchasing = false }
        message = nil
        do {
            try await AppStore.sync()
            await refresh()
            if !adsRemoved { message = String(localized: "Aucun achat à restaurer pour cet identifiant Apple.") }
        } catch StoreKitError.userCancelled {
        } catch {
            message = error.localizedDescription
        }
    }

    private func handle(_ result: VerificationResult<StoreKit.Transaction>) async {
        guard case .verified(let transaction) = result, transaction.productID == Self.removeAdsProductID else { return }
        setRemoved(transaction.revocationDate == nil)
        await transaction.finish()
    }

    private func setRemoved(_ removed: Bool) {
        adsRemoved = removed
        AppEnvironment.defaults.set(removed, forKey: "adsRemoved")
    }

    // MARK: Consent and ad start

    /// Google consent message (required in Switzerland, the EEA and the UK), then the iOS tracking
    /// request, then the ads SDK. Called from the library once the welcome is read and no capture runs,
    /// so nothing ever pops up while a session is starting; called again when the app returns to
    /// the front, until the consent service has answered once.
    func prepareAds() async {
        log("préparation : active \(Self.enabled), retirée \(adsRemoved), consentement obtenu \(consentSettled)")
        guard Self.enabled, !preparing, !consentSettled else { return }
        preparing = true
        defer { preparing = false }
        if !entitlementKnown { await readEntitlement() }
        guard !adsRemoved else { return }
        startIfAllowed()  // consent given in an earlier launch allows ads right away
        do {
            try await ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters())
            try await ConsentForm.loadAndPresentIfRequired(from: nil)
            consentSettled = true
        } catch {
            // Without a consent answer, ads stay off unless an earlier consent still applies.
            // Not settled: the next return to the library tries again.
            log("consentement : \(error.localizedDescription)")
        }
        log("consentement : statut \(ConsentInformation.shared.consentStatus.rawValue), pub autorisée \(ConsentInformation.shared.canRequestAds)")
        privacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        if ConsentInformation.shared.canRequestAds, ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
            _ = await ATTrackingManager.requestTrackingAuthorization()
        }
        startIfAllowed()
    }

    func presentPrivacyOptions() async {
        do { try await ConsentForm.presentPrivacyOptionsForm(from: nil) }
        catch { message = error.localizedDescription }
        privacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        startIfAllowed()
    }

    private func startIfAllowed() {
        canRequestAds = ConsentInformation.shared.canRequestAds
        guard canRequestAds, !adsStarted else { return }
        adsStarted = true
        MobileAds.shared.start()
        log("SDK démarré")
    }

    private func log(_ message: String) {
        #if DEBUG
        print("[Tembra Ads] \(message)")
        #endif
    }
}
