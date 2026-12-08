import Foundation
@main struct CheckpointPolicyTests {
    static func main() throws {
        let a = SpyderCheckpointAnchor(chain_id: "spider-names-devnet-1", genesis_hash: String(repeating: "a", count: 64), validator_set_hash: String(repeating: "b", count: 64))
        let other = SpyderCheckpointAnchor(chain_id: "other", genesis_hash: a.genesis_hash, validator_set_hash: a.validator_set_hash)
        func record(_ h: UInt64, _ time: UInt64, _ hash: String = "c", _ anchor: SpyderCheckpointAnchor? = nil) -> SpyderCheckpointRecord {
            .init(anchor: anchor ?? a, height: h, block_hash: String(repeating: hash, count: 64), timestamp_ms: time, balance_root: String(repeating: "d", count: 64), identity_root: nil)
        }
        var count = 0
        func pass(_ old: SpyderCheckpointRecord?, _ next: SpyderCheckpointRecord, _ floor: UInt64 = 0, _ required: Bool = false) throws {
            try SpyderCheckpointPolicy.advance(previous: old, next: next, anchor: a, floor: floor, requirePrevious: required); count += 1
        }
        func reject(_ old: SpyderCheckpointRecord?, _ next: SpyderCheckpointRecord, _ floor: UInt64 = 0, _ required: Bool = false) {
            do { try SpyderCheckpointPolicy.advance(previous: old, next: next, anchor: a, floor: floor, requirePrevious: required); fatalError("invalid checkpoint accepted") }
            catch { count += 1 }
        }
        let first = record(10, 100), next = record(11, 101)
        try pass(nil, first); try pass(first, first, 10, true); try pass(first, next, 11, true)
        reject(nil, first, 0, true); reject(nil, first, 11); reject(next, first)
        reject(first, record(10, 100, "e")); reject(first, record(10, 101)); reject(first, record(11, 99))
        reject(first, record(11, 101, "c", other)); reject(record(10, 100, "c", other), next)
        reject(first, record(11, 101, "z")); reject(nil, record(0, 100))
        let encoded = try JSONEncoder().encode(next)
        let decoded = try JSONDecoder().decode(SpyderCheckpointRecord.self, from: encoded)
        precondition(decoded == next); count += 1
        print("PASS \(count) checkpoint policy scenarios (not Keychain integration)")
    }
}
