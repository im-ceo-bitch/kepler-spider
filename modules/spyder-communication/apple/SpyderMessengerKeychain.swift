#if canImport(Security)
import Foundation
import Security

/// Add-only independent messenger credentials. Never regenerates a missing key
/// for an existing database. Uses the same owner, device and chain on every open.
/// One coordinator per process; concurrent creation returns duplicate, not replace.
actor SpyderMessengerKeychain {
    enum Failure: Error { case invalid, missing, keychain(OSStatus) }
    private let account: String
    init(chain: String, genesis: String, identity: String, device: String) throws {
        guard !chain.isEmpty, chain.utf8.count <= 128, chain.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) || (97...122).contains($0) }),
              [genesis,identity,device].allSatisfy({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }) else { throw Failure.invalid }
        account = "\(chain):\(genesis):\(identity):\(device)"
    }
    private func query() -> [String: Any] {
        var q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"com.spyder.wallet.messenger.keys.v1", kSecAttrAccount as String:account,
            kSecAttrSynchronizable as String:false]
        #if os(macOS)
        q[kSecUseDataProtectionKeychain as String] = true
        #endif
        return q
    }
    private var accessibility: CFString {
        #if os(macOS)
        return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        return kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
    }
    private func readRecord() throws -> Data? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        // Check protection on the same item as the returned bytes. Filtering
        // the lookup by accessibility could misclassify a weak item as absent.
        guard let item = result as? [String: Any],
              item[kSecAttrAccessible as String] as? String == accessibility as String,
              let data = item[kSecValueData as String] as? Data,
              data.count <= SpyderMessengerKeyMaterial.recordLimit else { throw Failure.invalid }
        return data
    }
    private func insertRecord(_ data: Data) throws {
        var add = query()
        add[kSecAttrAccessible as String] = accessibility
        add[kSecValueData as String] = data
        let saved = SecItemAdd(add as CFDictionary, nil)
        guard saved == errSecSuccess else { throw Failure.keychain(saved) }
    }
    func open(allowCreate: Bool, databaseExists: Bool) throws -> SpyderMessengerKeyMaterial {
        do {
            return try SpyderMessengerKeyMaterial.open(allowCreate: allowCreate, databaseExists: databaseExists,
                                                       read: readRecord, insert: insertRecord)
        } catch SpyderMessengerKeyMaterial.Failure.missing { throw Failure.missing }
        catch SpyderMessengerKeyMaterial.Failure.invalid { throw Failure.invalid }
    }
}
/// Device-local, non-synchronizing contact hints. No messages, secrets or trust
/// decisions are written here. The native host verifies every restored contact.
@MainActor enum SpyderKnownPeerKeychain {
    static func store(chain: String, genesis: String, identity: String, device: String) -> SpyderKnownPeerStore {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.spyder.wallet.messenger.peer-hints.v1",
            kSecAttrAccount as String: "\(chain):\(genesis):\(identity):\(device)",
            kSecAttrSynchronizable as String: false]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        let base = query
        return SpyderKnownPeerStore(load: {
            var q = base; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw SpyderMessengerKeychain.Failure.keychain(status) }
            guard let data = item as? Data, data.count <= 16_384 else { throw SpyderMessengerKeychain.Failure.invalid }
            return data
        }, save: { data in
            guard data.count <= 16_384 else { throw SpyderMessengerKeychain.Failure.invalid }
            let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if status == errSecSuccess { return }
            guard status == errSecItemNotFound else { throw SpyderMessengerKeychain.Failure.keychain(status) }
            var add = base; add[kSecValueData as String] = data
            #if os(macOS)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #else
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
            #endif
            let saved = SecItemAdd(add as CFDictionary, nil)
            guard saved == errSecSuccess else { throw SpyderMessengerKeychain.Failure.keychain(saved) }
        })
    }
}
#endif
