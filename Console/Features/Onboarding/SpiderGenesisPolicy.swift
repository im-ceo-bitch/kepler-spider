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
    static let legalVersion = "pilot-2026-12-29-v2"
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
        // The device panel writes this extra field for revocation. Older
        // enrollment entries omit it. Both readers must retain its meaning.
        let target: String?
        enum Failure: Error { case damaged }

        init(stage: String, until: UInt64, target: String? = nil) {
            self.stage = stage
            self.until = until
            self.target = target
        }

        static func read(key: String, defaults: UserDefaults = .standard,
                         validTarget: (String) -> Bool) throws -> Self? {
            guard let raw = defaults.object(forKey: key) else { return nil }
            guard let data = raw as? Data, data.count <= 4096,
                  let entry = try? JSONDecoder().decode(Self.self, from: data),
                  ["unregistered", "device_missing", "device_active"].contains(entry.stage),
                  entry.until > 0 else { throw Failure.damaged }
            if let target = entry.target {
                guard entry.stage == "device_active", validTarget(target) else { throw Failure.damaged }
            }
            return entry
        }

        func waiting(stage current: String, height: UInt64, activeName: String?,
                     confirmedRevocation: (String) -> Bool = { _ in false }) -> Bool {
            guard height <= until else { return false }
            if let target { return !confirmedRevocation(target) }
            return stage == current && !(current == "device_active" && activeName != nil)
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
