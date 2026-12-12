import Foundation
@main struct GenesisDriver {
    static func main() throws {
        let cases: [(String, String?, Int)] = [
            ("unregistered", nil, 1), ("device_missing", nil, 2), ("device_missing", "old.spyder", 2),
            ("device_blocked", "old.spyder", 2), ("device_active", nil, 3), ("device_active", "old.spyder", 4), ("unknown", "old.spyder", 1)
        ]
        for (stage, name, expected) in cases { precondition(SpiderGenesisPolicy.completedNetworkStages(stage: stage, activeName: name) == expected) }
        let p = SpiderGenesisPolicy.Pending(stage: "device_missing", until: 42)
        precondition(p.waiting(stage: "device_missing", height: 42, activeName: "old.spyder"))
        precondition(!p.waiting(stage: "device_missing", height: 43, activeName: "old.spyder"))
        precondition(!p.waiting(stage: "device_active", height: 10, activeName: "old.spyder"))
        let q = SpiderGenesisPolicy.Pending(stage: "device_active", until: 42)
        precondition(q.waiting(stage: "device_active", height: 42, activeName: nil))
        precondition(!q.waiting(stage: "device_active", height: 42, activeName: "new.spyder"))
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(SpiderGenesisPolicy.Pending.self, from: data)
        precondition(decoded == p)
        precondition(SpiderGenesisPolicy.pendingOperationKey(genesis: "g", identity: "i", device: "d") == "spyder.identity.pending.v1.g.i.d")
        precondition(SpiderGenesisPolicy.profileKey(account: "a") != SpiderGenesisPolicy.profileKey(account: "b"))
        precondition(SpiderGenesisPolicy.recoveryKey(account: "a") != SpiderGenesisPolicy.recoveryKey(account: "b"))
        print("PASS: 16 Genesis policy scenarios")
    }
}
