import Foundation

/// Installation-local authorization. Keychain discovery is deliberately NOT a session.
enum WalletSessionPolicy {
    static let key = "spyder.wallet.session.installation.v1"

    static func authorizedIDs(session: Bool?, savedIDs: [String], selectedID: String?, availableIDs: Set<String>) -> [String] {
        // Older releases persisted metadata and selection only in this app's sandbox.
        // Preserve an existing installation on upgrade; an empty sandbox must sign in.
        guard session == true || (session == nil && selectedID.map { savedIDs.contains($0) } == true) else { return [] }
        var seen = Set<String>()
        return savedIDs.filter { availableIDs.contains($0) && seen.insert($0).inserted }
    }
}
