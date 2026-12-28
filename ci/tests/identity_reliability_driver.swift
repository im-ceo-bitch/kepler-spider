import Foundation

/// Synthetic inputs, isolated preferences suite, no Keychain or network.
@main struct IdentityReliabilityDriver {
    static func main() throws {
        let suite = "spyder.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("No defaults suite") }
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Pending = SpiderGenesisPolicy.Pending
        let key = SpiderGenesisPolicy.pendingOperationKey(genesis: "a", identity: "b", device: "c")
        func read() throws -> Pending? {
            try Pending.read(key: key, defaults: defaults, validTarget: SpyderIdentityProfilePolicy.validIdentity)
        }
        let absent = try read()
        precondition(absent == nil)
        let target = String(repeating: "a", count: 64)
        for value in [
            "not-data",
            Data(repeating: 0, count: 4097),
            Data("{}".utf8),
            try JSONEncoder().encode(Pending(stage: "unknown", until: 41)),
            try JSONEncoder().encode(Pending(stage: "unregistered", until: 0)),
            try JSONEncoder().encode(Pending(stage: "device_active", until: 42, target: "oops")),
            try JSONEncoder().encode(Pending(stage: "device_active", until: 42, target: String(repeating: "0", count: 64))),
            try JSONEncoder().encode(Pending(stage: "device_missing", until: 42, target: target))
        ] as [Any] {
            defaults.set(value, forKey: key)
            do {
                _ = try read()
                preconditionFailure("Invalid pending metadata accepted")
            } catch Pending.Failure.damaged {
                precondition(defaults.object(forKey: key) != nil)
            }
        }

        let legacy = Data(#"{"stage":"device_active","until":42}"#.utf8)
        defaults.set(legacy, forKey: key)
        guard let enrollment = try read() else { fatalError("Enrollment lost") }
        precondition(enrollment.target == nil)
        precondition(enrollment.waiting(stage: "device_active", height: 42, activeName: nil))
        precondition(!enrollment.waiting(stage: "device_active", height: 42, activeName: "sample.spyder"))
        precondition(!enrollment.waiting(stage: "device_active", height: 43, activeName: nil))

        let revoke = Pending(stage: "device_active", until: 42, target: target)
        defaults.set(try JSONEncoder().encode(revoke), forKey: key)
        guard let outstanding = try read() else { fatalError("Revocation lost") }
        precondition(outstanding == revoke)
        precondition(outstanding.waiting(stage: "device_active", height: 42, activeName: "sample.spyder"))
        precondition(outstanding.waiting(stage: "device_active", height: 42, activeName: nil, confirmedRevocation: { $0 == "other" }))
        precondition(!outstanding.waiting(stage: "device_active", height: 42, activeName: nil, confirmedRevocation: { $0 == target }))
        precondition(!outstanding.waiting(stage: "device_active", height: 43, activeName: nil))

        // Tests input shape and editor errors only, not BIP-39 validity.
        var recovery = RecoveryInputModel()
        let synthetic = Array(repeating: "sample", count: 24).joined(separator: " ")
        precondition(recovery.paste(synthetic))
        precondition(recovery.candidate(hasInputIssue: false, requiredCount: 24) == synthetic)
        let pasteAccepted = recovery.paste("bad paste")
        precondition(!pasteAccepted && recovery.completePhrase == synthetic)
        precondition(recovery.candidate(hasInputIssue: !pasteAccepted, requiredCount: 24) == nil)
        let editAccepted = recovery.edit("wrong123", at: 0)
        precondition(!editAccepted && recovery.candidate(hasInputIssue: !editAccepted, requiredCount: 24) == nil)
        precondition(recovery.edit("replacement", at: 0))
        precondition(recovery.candidate(hasInputIssue: false, requiredCount: 24)?.hasPrefix("replacement ") == true)
        precondition(recovery.candidate(hasInputIssue: false, requiredCount: 12) == nil)
        recovery.reset(count: 24)
        precondition(recovery.candidate(hasInputIssue: false, requiredCount: 24) == nil)
        print("PASS pending operation and recovery input policies")
    }
}
