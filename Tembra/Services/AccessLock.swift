import LocalAuthentication
import Observation
import Foundation
import Security

/// Where the « protect with Face ID / Touch ID » choice lives. Preferences are a plain file
/// that any process of the user can rewrite (`defaults write … privacyLock false`); the
/// keychain entry belongs to Tembra alone, so the lock cannot be switched off from outside.
enum PrivacyLockStore {
    private static let key = "privacyLock"
    private static let service = "ch.joey.tembra.privacy-lock"

    private static var query: [String: Any] {
        // The data protection keychain on the Mac too: its entries are tied to the signed app,
        // where the login keychain would let another program of the user delete them.
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
         kSecUseDataProtectionKeychain as String: true]
    }

    /// UI automation keeps its own preferences and never touches the keychain.
    private static var usesKeychain: Bool { AppEnvironment.testRunID == nil }

    /// Nil when the keychain cannot answer yet (before the first unlock after a restart):
    /// the caller stays locked and asks again later.
    static func load(defaults: UserDefaults = AppEnvironment.defaults) -> Bool? {
        guard usesKeychain else { return defaults.bool(forKey: key) }
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &item) {
        case errSecSuccess:
            defaults.removeObject(forKey: key)
            return (item as? Data) == Data([1])
        case errSecItemNotFound:
            // First launch of this version: carry the earlier preference over, once.
            let earlier = defaults.bool(forKey: key)
            if earlier { save(true, defaults: defaults) }
            return earlier
        case errSecMissingEntitlement:
            // A build without a keychain of its own (unsigned, tests): preferences, as before.
            return defaults.bool(forKey: key)
        default:
            return nil
        }
    }

    /// Returns false when the keychain refused; the choice is then kept in the preferences.
    @discardableResult
    static func save(_ enabled: Bool, defaults: UserDefaults = AppEnvironment.defaults) -> Bool {
        guard usesKeychain else { defaults.set(enabled, forKey: key); return true }
        let value = Data([enabled ? 1 : 0])
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: value] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = value
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { defaults.set(enabled, forKey: key); return false }
        defaults.removeObject(forKey: key)
        return true
    }
}

@MainActor @Observable final class AccessLock {
    /// Locked while the stored choice is not known: never open by default.
    private(set) var enabled: Bool
    @ObservationIgnored private var known: Bool
    private(set) var unlocked = false
    private(set) var authenticating = false
    var message: String?
    var canRead: Bool { !enabled || unlocked }

    init() {
        let stored = PrivacyLockStore.load()
        enabled = stored ?? true
        known = stored != nil
    }

    /// Reads the choice again when the first reading could not be made (the app was started
    /// before the device was unlocked).
    func refresh() {
        guard !known, let stored = PrivacyLockStore.load() else { return }
        known = true; enabled = stored
    }
    func lock() { unlocked = false }
    func authenticate() async -> Bool {
        refresh()
        guard !authenticating else { return false }
        authenticating = true; defer { authenticating = false }
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Annuler")
        do {
            let accepted = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Accéder à vos séances Tembra"))
            unlocked = accepted; message = nil; return accepted
        } catch { message = Self.retryMessage; return false }
    }
    #if os(macOS)
    /// Macs without a Touch ID sensor (Mac mini, Mac Studio, a closed MacBook) use the password.
    static var hasTouchID: Bool {
        let context = LAContext()
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) && context.biometryType == .touchID
    }
    static var method: String { hasTouchID ? "Touch ID" : String(localized: "le mot de passe du Mac") }
    static var unlockTitle: String { hasTouchID ? String(localized: "Déverrouiller avec Touch ID") : String(localized: "Déverrouiller") }
    static var retryMessage: String { String(localized: "Accès verrouillé. Réessayez avec Touch ID ou le mot de passe du Mac.") }
    #else
    static let method = "Face ID"
    static var retryMessage: String { String(localized: "Accès verrouillé. Réessayez avec Face ID ou le code de l’iPhone.") }
    #endif
    func setEnabled(_ value: Bool) async {
        guard await authenticate() else { return }
        enabled = value; known = true; PrivacyLockStore.save(value)
    }
}
