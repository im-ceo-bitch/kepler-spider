import Foundation

/// Non-secret installation metadata only. Cryptographic credentials and chain
/// confirmations remain authoritative; these values never authorize a session.
enum SpiderGenesisPolicy {
    static let pendingKey = "spyder.messenger.genesis.pendingAccount.v1"
    // Presentation preference only, scoped to the exact already-authorized root.
    // Deferred registration never clears the authoritative pending marker.
    static let deferredKey = "spyder.messenger.genesis.deferredAccount.v1"
    enum Destination: Equatable { case registeredHome, genesis, localHome, invalid }
    static func destination(pending: String, deferred: String, authorizedAccount: String?) -> Destination {
        guard !pending.isEmpty else { return .registeredHome }
        guard let authorizedAccount, !authorizedAccount.isEmpty, pending == authorizedAccount else { return .invalid }
        return deferred == authorizedAccount ? .localHome : .genesis
    }
    static func registrationPending(defaults: UserDefaults = .standard) -> Bool {
        guard let value = defaults.object(forKey: pendingKey) else { return false }
        guard let account = value as? String else { return true }
        return !account.isEmpty
    }
    static let termsKey = "spyder.messenger.genesis.acceptedLegalVersion"
    static let legalVersion = "pilot-2026-12-12-v1"
    static var systemLanguage: String {
        language(for: Locale.preferredLanguages.first ?? "en")
    }
    static func language(for preferred: String) -> String {
        let raw = preferred.lowercased()
        if raw == "ru" || raw.hasPrefix("ru-") || raw.hasPrefix("ru_") { return "ru" }
        if raw == "uz" || raw.hasPrefix("uz-") || raw.hasPrefix("uz_") { return "uz" }
        return "en"
    }
    static func completedNetworkStages(stage: String, activeName: String?) -> Int {
        switch stage {
        case "unregistered": return 1
        case "device_missing", "device_blocked": return 2
        case "device_active": return activeName == nil ? 3 : 4
        default: return 1
        }
    }
    /// Compatible with the existing manual network enrollment panel. A lost
    /// HTTP response must not trigger a second operation before proof/expiry.
    struct Pending: Codable, Equatable {
        let stage: String
        let until: UInt64
        func waiting(stage current: String, height: UInt64, activeName: String?) -> Bool {
            stage == current && height <= until && !(current == "device_active" && activeName != nil)
        }
    }
    static func pendingOperationKey(genesis: String, identity: String, device: String) -> String {
        "spyder.identity.pending.v1.\(genesis).\(identity).\(device)"
    }
    static func profileKey(account: String) -> String { "spyder.genesis.profile.v1." + account }
    static func recoveryKey(account: String) -> String { "spyder.genesis.recoveryConfirmed.v1." + account }
    struct Profile: Codable, Equatable {
        var name = ""
        var domain = ""
        var bio = ""
    }
}
