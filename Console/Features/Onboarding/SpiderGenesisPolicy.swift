import Foundation

/// Non-secret installation metadata only. Cryptographic credentials and chain
/// confirmations remain authoritative; these values never authorize a session.
enum SpiderGenesisPolicy {
    static let pendingKey = "spyder.messenger.genesis.pendingAccount.v1"
    static let termsKey = "spyder.messenger.genesis.acceptedLegalVersion"
    static let legalVersion = "pilot-2026-12-12-v1"
    static var systemLanguage: String {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") == true ? "ru" : "en"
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
