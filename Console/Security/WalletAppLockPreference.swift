import Foundation

/// Only the presentation gate. Keychain access control and transaction authentication are independent.
enum WalletAppLockPreference {
    static let key = "spyder.wallet.appLock.enabled.v2"
    static func initiallyUnlocked(hasWallet: Bool, enabled: Bool) -> Bool { hasWallet && !enabled }
    static func canResumeWithoutPrompt(wasUnlocked: Bool, enabled: Bool) -> Bool { wasUnlocked && !enabled }
}
