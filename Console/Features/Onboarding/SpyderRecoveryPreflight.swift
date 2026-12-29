import Foundation
import LocalAuthentication
import SpyderCore

/// Keychain items can outlive the installation's binding. Preflight never
/// installs a credential, opens Pass, writes a seed, or authorizes a session.
enum SpyderRecoveryPreflight {
    static func canStartFresh() -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        defer { context.invalidate() }
        do { return try PersonalIdentityStore.unlock(role: .wallet, context: context) == nil }
        catch { return false } // A denied read is not proof of absence.
    }

    static func verify(account: String?, importedID: String?, binding: SpyderPersonalBinding?,
                       context: LAContext, reason: String) async throws {
        try Task.checkCancellation()
        let device = try PersonalIdentityStore.unlock(role: .wallet, context: context)
        try Task.checkCancellation()
        let owner: String?
        if SpyderIDRepository.hasVault() {
            let key = try SpyderIDRepository.key(context: context, allowCreate: false)
            owner = try SpyderIDRepository.owner(key: key)
        } else {
            guard binding == nil else { throw SpyderIDFailure.missingKey }
            owner = nil
        }
        try Task.checkCancellation()
        let expected = try SpyderRecoveryOwnership.expected(binding: binding?.identityID,
                                                            device: device?.identityID, owner: owner)
        if let account {
            guard importedID == nil, binding == nil || binding?.accountID == account else {
                throw SpyderIDFailure.identityMismatch
            }
            // A stale installation may have several seeds and no account
            // mapping. Check the selected key before WalletAccess activates it.
            if let expected, binding == nil {
                let words = try WalletVault.revealForSigning(id: account, reason: reason, context: context)
                guard words.count == 24, try PersonalIdentity.identityID(words.joined(separator: " ")) == expected else {
                    throw SpyderIDFailure.identityMismatch
                }
            }
        } else {
            guard let importedID, SpyderIdentityProfilePolicy.validIdentity(importedID),
                  expected == nil || expected == importedID else { throw SpyderIDFailure.identityMismatch }
        }
        try Task.checkCancellation()
    }
}
