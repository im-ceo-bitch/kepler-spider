import Foundation
import CryptoKit
import LocalAuthentication
import SpyderCore

struct SpyderPersonalPrepared {
    let binding: SpyderPersonalBinding
    let certificate: PersonalDeviceCertificate
    let key: SymmetricKey
    let records: [SpyderIDRecord]
}

/// One setup path for onboarding, existing installs and Vault. Serializes provisioning;
/// a conflicting concurrent request retries instead of replacing any identity or data.
actor SpyderPersonalSetup {
    static let shared = SpyderPersonalSetup()
    private var preparing = false

    func prepare(accounts: [String], context: LAContext) async throws -> SpyderPersonalPrepared {
        guard !preparing else { throw SpyderIDFailure.setupBusy }
        preparing = true
        defer { preparing = false }
        _ = try await SpyderIDRepository.authenticate(context: context)
        try Task.checkCancellation()
        let saved = try SpyderPersonalBinding.read()
        if saved != nil, !SpyderIDRepository.hasVault() { throw SpyderIDFailure.missingKey }
        let key = try SpyderIDRepository.key(context: context, allowCreate: true)
        let owner = try SpyderIDRepository.owner(key: key)
        if owner != nil, !SpyderIDRepository.hasVault() { throw SpyderIDFailure.missingKey }
        let existing = try PersonalIdentityStore.unlock(role: .wallet, context: context)
        let expected = existing?.identityID ?? owner ?? saved?.identityID
        if let owner, let expected, owner != expected { throw SpyderIDFailure.identityMismatch }
        if let saved, let expected, saved.identityID != expected { throw SpyderIDFailure.identityMismatch }
        let candidates = try SpyderPersonalBinding.candidates(accounts: accounts, saved: saved, hasExistingOwner: expected != nil)
        let binding: SpyderPersonalBinding
        let certificate: PersonalDeviceCertificate
        if let saved, let existing, saved.identityID == existing.identityID {
            // Existing signed credential + authenticated owner protect this stable binding.
            // Seed access is required only when enrolling, repairing or exporting.
            binding = saved; certificate = existing
        } else {
            var match: (String, String, String)?
            for account in candidates {
                try Task.checkCancellation()
                let phrase = try SpyderSeedRecovery.withWallet(account) { $0 }
                guard phrase.split(separator: " ").count == 24 else {
                    continue
                }
                let id = try PersonalIdentity.identityID(phrase)
                if expected == nil || id == expected { match = (account, id, phrase); break }
            }
            guard let (account, id, phrase) = match else {
                throw expected == nil ? SpyderIDFailure.legacyIdentity : SpyderIDFailure.identityMismatch
            }
            binding = SpyderPersonalBinding(accountID: account, identityID: id)
            try Task.checkCancellation()
            if let existing { certificate = existing }
            else { certificate = try await PersonalIdentityStore.enroll(phrase: phrase, role: .wallet) }
            guard certificate.identityID == id else { throw SpyderIDFailure.identityMismatch }
        }
        try Task.checkCancellation()
        try SpyderIDRepository.initialize(context: context, key: key)
        try SpyderIDRepository.bindOwner(binding.identityID, key: key)
        let records = try SpyderIDRepository.load(key: key)
        try binding.persist()
        return SpyderPersonalPrepared(binding: binding, certificate: certificate, key: key, records: records)
    }
    /// Compatibility only: a 12-word legacy wallet may read its pre-existing local
    /// vault without creating a new identity or pretending it is a unified vault.
    func openExistingLegacy(context: LAContext) throws -> (SymmetricKey, [SpyderIDRecord]) {
        guard !preparing, try SpyderPersonalBinding.read() == nil,
              SpyderIDRepository.hasVault() || SpyderIDRepository.hasLegacyVault() else { throw SpyderIDFailure.legacyIdentity }
        try Task.checkCancellation()
        let key = try SpyderIDRepository.key(context: context, allowCreate: SpyderIDRepository.hasLegacyVault())
        guard try SpyderIDRepository.owner(key: key) == nil,
              try PersonalIdentityStore.unlock(role: .wallet, context: context) == nil else { throw SpyderIDFailure.identityMismatch }
        try SpyderIDRepository.initialize(context: context, key: key)
        return (key, try SpyderIDRepository.load(key: key))
    }

}
