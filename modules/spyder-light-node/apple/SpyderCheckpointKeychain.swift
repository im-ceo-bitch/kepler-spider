#if canImport(Security)
import Foundation
import Security

/// Candidate adapter; not wired into Wallet. One owning actor/instance per anchor
/// and process, no other writers. ThisDeviceOnly prevents migration via normal
/// backups, not rollback by a privileged attacker or deletion of all local state.
/// A trusted external minimum height and explicit recovery procedure are still
/// required. Never reset automatically on a Keychain error or missing record.
public actor SpyderCheckpointKeychain {
    public enum Failure: Error { case keychain(OSStatus), malformed, missing }
    private let anchor: SpyderCheckpointAnchor
    private let service = "com.spyder.wallet.messenger.checkpoint.v1"
    private let account: String
    public init(anchor: SpyderCheckpointAnchor) {
        self.anchor = anchor
        self.account = "\(anchor.chain_id):\(anchor.genesis_hash):\(anchor.validator_set_hash)"
    }
    private func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
    public func restore(floor: UInt64, requireExisting: Bool) throws -> SpyderCheckpointRecord? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound {
            if requireExisting || floor > 0 { throw Failure.missing }; return nil
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data, data.count <= 16 * 1024,
              let checkpoint = try? JSONDecoder().decode(SpyderCheckpointRecord.self, from: data) else { throw Failure.malformed }
        try SpyderCheckpointPolicy.validate(checkpoint, anchor: anchor, floor: floor)
        return checkpoint
    }
    /// Call after successful Rust verification; don't publish trust before this
    /// returns. An explicit enrollment/recovery path must authorize first write.
    public func persistVerified(_ next: SpyderCheckpointRecord, floor: UInt64, requireExisting: Bool) throws {
        let previous = try restore(floor: 0, requireExisting: requireExisting)
        try SpyderCheckpointPolicy.advance(previous: previous, next: next, anchor: anchor, floor: floor, requirePrevious: requireExisting)
        if previous == next { return }
        let data = try JSONEncoder().encode(next)
        if previous == nil {
            var q = query()
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecValueData as String] = data
            let status = SecItemAdd(q as CFDictionary, nil)
            guard status == errSecSuccess else { throw Failure.keychain(status) }
        } else {
            let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard status == errSecSuccess else { throw Failure.keychain(status) }
        }
    }
}
#endif
