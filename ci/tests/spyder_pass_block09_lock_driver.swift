import Foundation
@main struct Check {
 static func main() {
  let name = "block09-" + UUID().uuidString
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  defaults.set(true, forKey: WalletAppLockPreference.key)
  precondition(!WalletAppLockPreference.launchEnabled(defaults: defaults))
  precondition(WalletAppLockPreference.initiallyUnlocked(hasWallet: true, enabled: false))
  precondition(!WalletAppLockPreference.initiallyUnlocked(hasWallet: false, enabled: false))
  defaults.set(true, forKey: WalletAppLockPreference.key)
  precondition(WalletAppLockPreference.launchEnabled(defaults: defaults))
  precondition(!WalletAppLockPreference.initiallyUnlocked(hasWallet: true, enabled: true))
  print("PASS 5 app lock migration scenarios")
 }
}
