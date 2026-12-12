import Foundation

@main struct NetworkConfigTests {
    static let hash = String(repeating: "a", count: 64)
    static let other = String(repeating: "b", count: 64)
    static func fixture() -> [String: Any] {
        ["version":1, "anchor":["chain_id":"spider-names-devnet-1", "genesis_hash":hash, "validator_set_hash":other],
         "validators":["chain_id":"spider-names-devnet-1", "genesis_hash":hash, "members":[["public_key":hash,"power":1]]],
         "proof_origins":["https://proof-a.example","https://proof-b.example"], "directory_origins":["https://directory-a.example","https://directory-b.example"],
         "listen_addresses":["/ip4/0.0.0.0/tcp/0"],"max_age_ms":300000,"max_future_ms":10000,"minimum_height":0]
    }
    static func load(_ object: [String: Any]) throws -> SpyderMessengerNetworkConfig {
        try SpyderMessengerNetworkConfig.decode(JSONSerialization.data(withJSONObject: object))
    }
    static func reject(_ body: () throws -> Void) {
        do { try body(); preconditionFailure("invalid configuration accepted") } catch {}
    }
    static func main() throws {
        let config = try load(fixture())
        precondition(config.identity_submit_origin == nil)
        reject { try config.validateFreshEnrollment() }
        var writable = fixture(); writable["identity_submit_origin"] = "https://proof-a.example"
        let writableConfig = try load(writable)
        precondition(writableConfig.identity_submit_origin?.absoluteString == "https://proof-a.example")
        try writableConfig.validateFreshEnrollment()
        var incompatible = writable; incompatible["minimum_height"] = 1
        reject { try load(incompatible).validateFreshEnrollment() }
        for bad in ["https://unknown.example", "http://proof-a.example", "https://proof-a.example/other", "https://user@proof-a.example"] {
            var modified = fixture(); modified["identity_submit_origin"] = bad; reject { _ = try load(modified) }
        }
        let relay = "/ip4/127.0.0.1/tcp/4001/p2p/12D3KooWDpJ7As7BWAwRMfu1VU2WCqNjvq387JEYKDBj4kx6nXTN"
        var withRelay = fixture(); withRelay["relay_addresses"] = [relay]
        let relayConfig = try load(withRelay)
        precondition(relayConfig.relay_addresses == [relay])
        for invalid in [[relay, relay], ["/dns4/a.workers.dev/tcp/4001/p2p/12D3KooWDpJ7As7BWAwRMfu1VU2WCqNjvq387JEYKDBj4kx6nXTN"], ["/ip4/127.0.0.1/tcp/4001"], [relay + "/p2p-circuit"], [relay.replacingOccurrences(of: "4001", with: "0")]] {
            var bad = fixture(); bad["relay_addresses"] = invalid; reject { _ = try load(bad) }
        }
        let hostWithRelay = try relayConfig.hostConfig(database: URL(fileURLWithPath: "/tmp/messages.sqlite"), checkpoint: nil, databaseExists: false)
        precondition((try! JSONSerialization.jsonObject(with: hostWithRelay) as! [String: Any])["relay_addresses"] as? [String] == [relay])
        let path = URL(fileURLWithPath: "/tmp/messages.sqlite")
        let first = try config.hostConfig(database: path, checkpoint: nil, databaseExists: false)
        let decoded = try JSONSerialization.jsonObject(with: first) as! [String: Any]
        precondition(decoded["min_height"] as? Int == 0 && decoded["database"] as? String == path.path)
        reject { _ = try config.hostConfig(database: path, checkpoint: nil, databaseExists: true) }
        reject { _ = try config.hostConfig(database: URL(string: "https://example.com/messages.sqlite")!, checkpoint: nil, databaseExists: false) }
        let checkpoint = SpyderCheckpointRecord(anchor: config.anchor, height: 10, block_hash: hash, timestamp_ms: 20, balance_root: other, identity_root: hash)
        let second = try config.hostConfig(database: path, checkpoint: checkpoint, databaseExists: true)
        let resumed = try JSONSerialization.jsonObject(with: second) as! [String: Any]
        precondition(resumed["min_height"] as? Int == 10 && (resumed["checkpoint"] as? [String:Any])?["height"] as? Int == 10)
        var floor = fixture(); floor["minimum_height"] = 11
        let pinned = try load(floor)
        reject { _ = try pinned.hostConfig(database: path, checkpoint: checkpoint, databaseExists: true) }
        reject { _ = try pinned.hostConfig(database: path, checkpoint: nil, databaseExists: false) }
        for (key, value): (String, Any) in [
            ("version", 2),
            ("proof_origins", ["https://kepler-spider.helloiumrah.workers.dev", "https://b.example"]),
            ("directory_origins", ["https://A.WORKERS.DEV.", "https://b.example"]),
            ("proof_origins", ["https://workers.dev", "https://b.example"]),
            ("directory_origins", ["https://a.example.", "https://a.example"]), ("proof_origins", ["https://same.example", "https://same.example:443"]),
            ("directory_origins", ["http://a.example", "https://b.example"]),
            ("proof_origins", ["https://a.example/path", "https://b.example"]),
            ("listen_addresses", ["", "/ip4/0.0.0.0/tcp/0"]), ("max_age_ms", 0), ("max_future_ms", 60001),
            ("anchor", ["chain_id":"spider-devnet-1","genesis_hash":hash,"validator_set_hash":other]),
            ("validators", ["chain_id":"spider-names-devnet-1","genesis_hash":other,"members":[["public_key":hash,"power":1]]]),
            ("validators", ["chain_id":"spider-names-devnet-1","genesis_hash":hash,"members":[["public_key":hash,"power":0]]])
        ] { var bad = fixture(); bad[key] = value; reject { _ = try load(bad) } }
        print("PASS candidate network config: pinned chain, origin validation, minimum height, missing checkpoint, resume (test values only)")
    }
}
