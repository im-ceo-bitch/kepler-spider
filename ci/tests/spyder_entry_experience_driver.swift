import Foundation
import SpyderCore

/// Exercises the production policies with synthetic public identifiers only.
/// Never touches a device credential, active account or service.
@main @MainActor
struct SpyderEntryExperienceTests {
    typealias Plan = SpyderSetupPlan
    typealias Ticket = SpyderIdentitySessionTicket
    typealias Profile = SpyderIdentityProfilePolicy
    typealias Genesis = SpiderGenesisPolicy

    static let account = "entry-test"
    static let identity = String(repeating: "a", count: 64)
    static let otherIdentity = String(repeating: "b", count: 64)
    static let ticket = Ticket(epoch: UUID(), rootAccountID: account, identityID: identity)
    static let profileKey = Genesis.profileKey(account: account)

    static func withStore(_ test: @MainActor (UserDefaults) throws -> Void) throws {
        let suite = "spyder.entry.tests." + UUID().uuidString
        guard let store = UserDefaults(suiteName: suite) else { fatalError("Missing isolated defaults") }
        defer { store.removePersistentDomain(forName: suite) }
        try test(store)
    }

    static func reject(_ expected: Profile.Failure, _ action: @MainActor () throws -> Void) throws {
        do {
            try action()
            fatalError("Expected rejection: \(expected)")
        } catch let error as Profile.Failure {
            precondition(error == expected, "Unexpected rejection: \(error)")
        }
    }

    static func creation() throws {
        let raw = "  QA-Name.SPYDER  "
        let online = try Plan.creation(input: raw, localOnly: false, linked: true)
        let offline = try Plan.creation(input: raw, localOnly: true, linked: true)
        let unlinked = try Plan.creation(input: raw, localOnly: false, linked: false)
        let unnamed = try Plan.creation(input: "  ", localOnly: true, linked: true)
        precondition(online == .register("qa-name"))
        precondition(offline == .local("qa-name") && offline == unlinked && unnamed == .local(nil))
        for input in ["", "ab", "-abc", "abc-", "admin", "ROOT.spyder", "xn--test",
                      "abc.spyder.spyder", "имя", String(repeating: "a", count: 33)] {
            do {
                _ = try Plan.creation(input: input, localOnly: false, linked: true)
                fatalError("Accepted invalid username")
            } catch IdentityNetworkOperation.Failure.invalid {}
        }
    }

    static func registration(_ store: UserDefaults) throws {
        let plan = Plan.register("qa-name")
        store.set(account, forKey: WalletSessionPolicy.pendingSetupKey)
        store.set(Genesis.legalVersion, forKey: Genesis.termsKey)
        let existing = Genesis.Profile(name: "Local display", domain: "", bio: "Local bio")
        _ = try Profile.saveGenesis(account: account, expected: .init(), draft: existing, defaults: store)
        try plan.stageDraft(account: account, defaults: store)
        let staged = try Profile.read(account: account, defaults: store)
        precondition(staged == Genesis.Profile(name: existing.name, domain: "qa-name", bio: existing.bio))
        precondition(!Genesis.registrationPending(defaults: store))
        precondition(store.object(forKey: Genesis.deferredKey) == nil)
        let bytes = store.data(forKey: profileKey)
        guard let first = try plan.commit(ticket: ticket, linked: true, defaults: store) else {
            fatalError("No approval for confirmed registration")
        }
        precondition(store.data(forKey: profileKey) == bytes)
        precondition(store.string(forKey: Genesis.pendingKey) == account)
        precondition(store.string(forKey: Genesis.deferredKey) == "")
        precondition(first.ticket == ticket && first.name == "qa-name")
        precondition(first.consume(for: ticket, name: "qa-name"))
        precondition(!first.consume(for: ticket, name: "qa-name"))

        let wrongEpoch = Ticket(epoch: UUID(), rootAccountID: account, identityID: identity)
        let wrongRoot = Ticket(epoch: ticket.epoch, rootAccountID: "other", identityID: identity)
        let wrongID = Ticket(epoch: ticket.epoch, rootAccountID: account, identityID: otherIdentity)
        let mismatches: [(Ticket, String?)] = [(wrongEpoch, "qa-name"), (wrongRoot, "qa-name"),
            (wrongID, "qa-name"), (ticket, "another"), (ticket, nil)]
        for (candidate, name) in mismatches {
            guard let request = try plan.commit(ticket: ticket, linked: true, defaults: store) else {
                fatalError("Missing request")
            }
            precondition(!request.consume(for: candidate, name: name))
            precondition(!request.consume(for: ticket, name: "qa-name"), "Rejected request was reusable")
        }
        guard let cancelled = try plan.commit(ticket: ticket, linked: true, defaults: store) else {
            fatalError("Missing cancellable request")
        }
        cancelled.cancel()
        precondition(!cancelled.consume(for: ticket, name: "qa-name"))

        // A restore may inspect an existing identity, never publish an old draft.
        try Plan.restore.stageDraft(account: account, defaults: store)
        guard let restore = try Plan.restore.commit(ticket: ticket, linked: true, defaults: store),
              let stale = try Plan.restore.commit(ticket: ticket, linked: true, defaults: store) else {
            fatalError("Missing restore handoff")
        }
        precondition(restore.name == nil && restore.consume(for: ticket, name: nil))
        precondition(!restore.consume(for: ticket, name: nil))
        precondition(!stale.consume(for: ticket, name: "qa-name"))
        precondition(store.data(forKey: profileKey) == bytes)
    }

    static func firstRun(_ store: UserDefaults) throws {
        let plan = try Plan.creation(input: "First.Spyder", localOnly: false, linked: true)
        store.set(account, forKey: WalletSessionPolicy.pendingSetupKey)
        store.set(Genesis.legalVersion, forKey: Genesis.termsKey)
        try plan.stageDraft(account: account, defaults: store)
        let staged = try Profile.read(account: account, defaults: store)
        precondition(staged == Genesis.Profile(domain: "first"))
        guard let request = try plan.commit(ticket: ticket, linked: true, defaults: store),
              let pending = store.string(forKey: Genesis.pendingKey),
              let deferred = store.string(forKey: Genesis.deferredKey) else { fatalError("Incomplete setup") }
        precondition(Genesis.destination(pending: pending, deferred: deferred, authorizedAccount: account) == .genesis)
        precondition(Genesis.destination(pending: pending, deferred: deferred, authorizedAccount: "other") == .invalid)
        precondition(request.consume(for: ticket, name: "first"))
    }

    static func localRoutes() throws {
        let terms = Genesis.legalVersion
        let cases: [(Plan, Bool, String?)] = [
            (.local(nil), true, terms), (.local("qa-name"), true, terms), (.resume, true, terms),
            (.register("qa-name"), false, terms), (.restore, false, terms),
            (.register("qa-name"), true, nil), (.register("qa-name"), true, "expired"),
            (.restore, true, nil), (.restore, true, "expired")
        ]
        for (plan, linked, consent) in cases {
            try withStore { store in
                store.set(account, forKey: WalletSessionPolicy.pendingSetupKey)
                if let consent { store.set(consent, forKey: Genesis.termsKey) }
                // Simulate termination after staging a name but before system authentication.
                let initialPlan: Plan = plan == .resume ? .register("qa-name") : plan
                try initialPlan.stageDraft(account: account, defaults: store)
                let draft = store.data(forKey: profileKey)
                let request = try plan.commit(ticket: ticket, linked: linked, defaults: store)
                precondition(request == nil)
                precondition(store.data(forKey: profileKey) == draft)
                if let name = initialPlan.draftName {
                    let saved = try Profile.read(account: account, defaults: store)
                    precondition(saved.domain == name)
                } else {
                    precondition(draft == nil)
                }
                precondition(store.string(forKey: Genesis.pendingKey) == account)
                precondition(store.string(forKey: Genesis.deferredKey) == account)
                precondition(Genesis.registrationPending(defaults: store))
            }
        }
    }

    static func conflicts(_ store: UserDefaults) throws {
        let plan = Plan.register("qa-name")
        store.set(Genesis.legalVersion, forKey: Genesis.termsKey)
        for root in ["", String(repeating: "z", count: 129)] {
            store.set(root, forKey: WalletSessionPolicy.pendingSetupKey)
            let invalid = Ticket(epoch: ticket.epoch, rootAccountID: root, identityID: identity)
            try reject(.conflict) { try plan.stageDraft(account: root, defaults: store) }
            try reject(.invalid) { _ = try plan.commit(ticket: invalid, linked: true, defaults: store) }
            precondition(store.object(forKey: Genesis.profileKey(account: root)) == nil)
        }
        // UserDefaults.string(forKey:) may coerce numbers to strings. Only actual string markers count.
        store.set(42, forKey: WalletSessionPolicy.pendingSetupKey)
        let numeric = Ticket(epoch: ticket.epoch, rootAccountID: "42", identityID: identity)
        try reject(.conflict) { try plan.stageDraft(account: "42", defaults: store) }
        try reject(.conflict) { _ = try plan.commit(ticket: numeric, linked: true, defaults: store) }
        store.set(42, forKey: Genesis.pendingKey)
        precondition(!Plan.pendingMatches("42", defaults: store))
        store.removeObject(forKey: Genesis.pendingKey)
        for pending in [nil, "another" as Any?, 42 as Any?] {
            store.set(pending, forKey: WalletSessionPolicy.pendingSetupKey)
            try reject(.conflict) { try plan.stageDraft(account: account, defaults: store) }
            try reject(.conflict) { _ = try plan.commit(ticket: ticket, linked: true, defaults: store) }
        }
        store.set(account, forKey: WalletSessionPolicy.pendingSetupKey)
        for marker in ["another" as Any, 42 as Any, Data([0, 1]) as Any] {
            store.set(marker, forKey: Genesis.pendingKey)
            precondition(!Plan.pendingMatches(account, defaults: store))
            try reject(.conflict) { try plan.stageDraft(account: account, defaults: store) }
            for candidate in [plan, .restore, .resume, .local(nil)] {
                try reject(.conflict) { _ = try candidate.commit(ticket: ticket, linked: true, defaults: store) }
            }
            precondition(!Plan.pendingMatches(account, defaults: store))
            precondition(store.object(forKey: Genesis.deferredKey) == nil)
        }
        store.removeObject(forKey: Genesis.pendingKey)
        let invalid = Ticket(epoch: UUID(), rootAccountID: account, identityID: "invalid")
        try reject(.invalid) { _ = try plan.commit(ticket: invalid, linked: true, defaults: store) }
        try reject(.invalid) { try Plan.register("QA-NAME").stageDraft(account: account, defaults: store) }
        precondition(store.object(forKey: profileKey) == nil)
        let corrupt = Data([0xff, 0x00])
        store.set(corrupt, forKey: profileKey)
        try reject(.corrupt) { try plan.stageDraft(account: account, defaults: store) }
        try reject(.corrupt) { _ = try plan.commit(ticket: ticket, linked: true, defaults: store) }
        precondition(store.data(forKey: profileKey) == corrupt)
        let old = try JSONEncoder().encode(Genesis.Profile(name: "Saved", domain: "different", bio: "Keep"))
        store.set(old, forKey: profileKey)
        try reject(.conflict) { try plan.stageDraft(account: account, defaults: store) }
        try reject(.conflict) { _ = try plan.commit(ticket: ticket, linked: true, defaults: store) }
        precondition(store.data(forKey: profileKey) == old)
        precondition(store.object(forKey: Genesis.pendingKey) == nil)
        precondition(store.object(forKey: Genesis.deferredKey) == nil)
    }

    static func recoveryOwnership() throws {
        let choices: [String?] = [nil, identity, otherIdentity]
        for binding in choices {
            for device in choices {
                for owner in choices {
                    let inputs = [binding, device, owner]
                    if inputs.contains(identity) && inputs.contains(otherIdentity) {
                        try reject(.conflict) {
                            _ = try SpyderRecoveryOwnership.expected(binding: binding, device: device, owner: owner)
                        }
                    } else {
                        let expected = try SpyderRecoveryOwnership.expected(binding: binding, device: device, owner: owner)
                        precondition(expected == (binding ?? device ?? owner))
                    }
                }
            }
        }
        for bad in ["", "invalid", String(repeating: "0", count: 64),
                    String(repeating: "A", count: 64), String(repeating: "a", count: 63)] {
            try reject(.conflict) { _ = try SpyderRecoveryOwnership.expected(binding: bad, device: nil, owner: nil) }
            try reject(.conflict) { _ = try SpyderRecoveryOwnership.expected(binding: nil, device: bad, owner: nil) }
            try reject(.conflict) { _ = try SpyderRecoveryOwnership.expected(binding: nil, device: nil, owner: bad) }
        }
    }

    static func stepPermissions() {
        typealias Step = SpyderEnrollmentStep
        let prior: [Step?] = [nil] + Step.allCases.map { Optional($0) }
        for approval in Step.allCases {
            for previous in prior {
                let allowed: Set<Step>
                switch (approval, previous) {
                case (.register, nil): allowed = [.register, .device, .name]
                case (.register, .register): allowed = [.device, .name]
                case (.register, .device), (.name, nil): allowed = [.name]
                case (.device, nil): allowed = [.device]
                default: allowed = []
                }
                let actual = Set(Step.allCases.filter { approval.permits($0, after: previous) })
                precondition(actual == allowed)
            }
        }
    }

    static func main() throws {
        for name in ["aziz", String(repeating: "a", count: 32), String(repeating: "b", count: 30) + "-1"] {
            let variants = SpyderNameAlternatives.candidates(for: name)
            precondition(!variants.isEmpty && variants.count <= 3 && !variants.contains(name))
            precondition(variants.count == Set(variants).count)
            precondition(variants.allSatisfy { (try? IdentityNetworkOperation.label($0)) == $0 })
        }
        precondition(SpyderNameAlternatives.candidates(for: "admin").isEmpty)
        stepPermissions()
        try creation()
        try withStore { try firstRun($0) }
        try withStore { try registration($0) }
        try localRoutes()
        try withStore { try conflicts($0) }
        try recoveryOwnership()
        print("PASS entry plans, draft preservation, one-shot handoff and recovery ownership")
    }
}
