import Foundation
import SpyderCore

/// The result of a user choice. Never serialize a permission to submit.
enum SpyderSetupPlan: Equatable {
    case register(String)
    case local(String?)
    case restore
    case resume

    static func creation(input: String, localOnly: Bool, linked: Bool) throws -> Self {
        if localOnly && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .local(nil) }
        let name = try IdentityNetworkOperation.label(input)
        return localOnly || !linked ? .local(name) : .register(name)
    }

    var draftName: String? {
        switch self {
        case .register(let name): return name
        case .local(let name): return name
        case .restore, .resume: return nil
        }
    }

    /// Staging is synchronous immediately after add-only key creation. This
    /// preserves a public name draft across an interruption during local auth.
    /// No approval, private key, service session or recovery input is stored.
    @MainActor func stageDraft(account: String, defaults: UserDefaults = .standard) throws {
        switch self {
        case .resume, .restore: return
        case .register, .local: break
        }
        guard defaults.object(forKey: WalletSessionPolicy.pendingSetupKey) as? String == account,
              SpyderIdentityProfilePolicy.validAccount(account) else {
            throw SpyderIdentityProfilePolicy.Failure.conflict
        }
        try preserveDraft(account: account, defaults: defaults)
    }

    static func pendingMatches(_ account: String, defaults: UserDefaults = .standard) -> Bool {
        guard let raw = defaults.object(forKey: SpiderGenesisPolicy.pendingKey) else { return true }
        guard let pending = raw as? String else { return false }
        return pending.isEmpty || pending == account
    }

    private func preserveDraft(account: String, defaults: UserDefaults) throws {
        guard Self.pendingMatches(account, defaults: defaults) else {
            throw SpyderIdentityProfilePolicy.Failure.conflict
        }
        if let name = draftName {
            guard try IdentityNetworkOperation.label(name) == name else {
                throw SpyderIdentityProfilePolicy.Failure.invalid
            }
            let saved = try SpyderIdentityProfilePolicy.read(account: account, defaults: defaults)
            guard saved.domain.isEmpty || saved.domain == name else {
                throw SpyderIdentityProfilePolicy.Failure.conflict
            }
            if saved.domain != name {
                var draft = saved
                draft.domain = name
                _ = try SpyderIdentityProfilePolicy.saveGenesis(account: account, expected: saved,
                                                               draft: draft, defaults: defaults)
            }
        }
    }

    /// Called synchronously on the main actor after successful local authentication.
    /// Leave existing draft/profile data intact on restoration and interrupted setup.
    @MainActor func commit(ticket: SpyderIdentitySessionTicket, linked: Bool,
                           defaults: UserDefaults = .standard) throws -> SpyderEnrollmentRequest? {
        let account = ticket.rootAccountID
        guard SpyderIdentityProfilePolicy.validAccount(account),
              SpyderIdentityProfilePolicy.validIdentity(ticket.identityID) else {
            throw SpyderIdentityProfilePolicy.Failure.invalid
        }
        guard defaults.object(forKey: WalletSessionPolicy.pendingSetupKey) as? String == account else {
            throw SpyderIdentityProfilePolicy.Failure.conflict
        }
        try preserveDraft(account: account, defaults: defaults)
        // Write before WalletAccess.finishSetup. A killed process may resume a
        // pending setup but can never replay the in-memory request.
        defaults.set(account, forKey: SpiderGenesisPolicy.pendingKey)
        let connect: Bool
        switch self {
        case .register, .restore:
            connect = linked && defaults.string(forKey: SpiderGenesisPolicy.termsKey) == SpiderGenesisPolicy.legalVersion
        case .local, .resume:
            connect = false
        }
        defaults.set(connect ? "" : account, forKey: SpiderGenesisPolicy.deferredKey)
        guard connect else { return nil }
        return SpyderEnrollmentRequest(ticket: ticket, name: draftName)
    }
}

/// A one-shot UI handoff. It is neither an authentication credential nor
/// permission to bypass any network proof or individual system approval.
@MainActor final class SpyderEnrollmentRequest {
    let ticket: SpyderIdentitySessionTicket
    let name: String?
    private var spent = false
    private let deadline = ContinuousClock.now.advanced(by: .seconds(120))

    fileprivate init(ticket: SpyderIdentitySessionTicket, name: String?) {
        self.ticket = ticket
        self.name = name
    }
    func cancel() { spent = true }
    func consume(for ticket: SpyderIdentitySessionTicket, name: String?) -> Bool {
        guard !spent else { return false }
        spent = true
        return self.ticket == ticket && self.name == name && ContinuousClock.now < deadline
    }
}

/// Public IDs are compared before activating a restored account. Missing
/// metadata is allowed on a clean installation. Disagreement is never ignored.
enum SpyderRecoveryOwnership {
    static func expected(binding: String?, device: String?, owner: String?) throws -> String? {
        let known = [binding, device, owner].compactMap { $0 }
        guard known.allSatisfy(SpyderIdentityProfilePolicy.validIdentity), Set(known).count <= 1 else {
            throw SpyderIdentityProfilePolicy.Failure.conflict
        }
        return known.first
    }
}

/// One explicit choice permits only forward progress. In particular, approval
/// of a restored device does not authorize claiming the draft from that phone.
enum SpyderEnrollmentStep: CaseIterable {
    case inspect, register, device, name, activate, blocked

    var needsName: Bool { self == .register || self == .name }

    func permits(_ operation: Self, after previous: Self?) -> Bool {
        switch self {
        case .register:
            switch previous {
            case nil: return operation == .register || operation == .device || operation == .name
            case .register: return operation == .device || operation == .name
            case .device: return operation == .name
            default: return false
            }
        case .device, .name: return previous == nil && operation == self
        case .inspect, .activate, .blocked: return false
        }
    }
}

/// Candidate strings only. The UI may offer a candidate after the registry
/// has checked it for the current ID, and checks it again before signing.
enum SpyderNameAlternatives {
    static func candidates(for name: String) -> [String] {
        guard (try? IdentityNetworkOperation.label(name)) == name else { return [] }
        return ["1", "-2", "03"].compactMap { suffix in
            let stem = String(name.prefix(32 - suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let value = stem + suffix
            guard value != name, (try? IdentityNetworkOperation.label(value)) == value else { return nil }
            return value
        }
    }
}
