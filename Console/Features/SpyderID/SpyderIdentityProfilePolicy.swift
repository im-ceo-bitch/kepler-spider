import Foundation

/// Local profile metadata, compatible with the Genesis v1 schema and storage keys.
/// Never grants account access, changes a certified name, or writes network data.
enum SpyderIdentityProfilePolicy {
    enum Failure: Error, Equatable { case invalid, corrupt, conflict }
    static let maxName = 40
    static let maxBio = 160
    static let maxAvatarBytes = 512 * 1024

    static func canPresentNetworkName(candidate: Bool, ready: Bool, active: Bool,
                                      localIdentity: String?, providerIdentity: String?) -> Bool {
        candidate && ready && active && localIdentity != nil && localIdentity == providerIdentity
    }

    static func validAccount(_ account: String) -> Bool {
        !account.isEmpty && account.utf8.count <= 128
    }
    static func validIdentity(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        } && value.utf8.contains(where: { $0 != 48 })
    }

    static func read(account: String, defaults: UserDefaults = .standard) throws -> SpiderGenesisPolicy.Profile {
        guard validAccount(account) else { throw Failure.invalid }
        let key = SpiderGenesisPolicy.profileKey(account: account)
        guard let data = defaults.data(forKey: key) else {
            guard defaults.object(forKey: key) == nil else { throw Failure.corrupt }
            return .init()
        }
        guard data.count <= 16_384,
              let value = try? JSONDecoder().decode(SpiderGenesisPolicy.Profile.self, from: data),
              value.name.count <= maxName, value.bio.count <= maxBio, value.domain.count <= 64 else {
            throw Failure.corrupt
        }
        return value
    }

    /// Optimistic local edit: do not overwrite a concurrent Genesis/editor change.
    /// Keep the persisted domain verbatim. This is not a name-registration endpoint.
    static func save(account: String, expected: SpiderGenesisPolicy.Profile, name: String, bio: String,
                     defaults: UserDefaults = .standard) throws -> SpiderGenesisPolicy.Profile {
        guard name.count <= maxName, bio.count <= maxBio,
              name.utf8.count <= 2048, bio.utf8.count <= 8192 else { throw Failure.invalid }
        let current = try read(account: account, defaults: defaults)
        guard current == expected else { throw Failure.conflict }
        var updated = current
        updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.bio = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = try JSONEncoder().encode(updated)
        guard encoded.count <= 16_384 else { throw Failure.invalid }
        defaults.set(encoded, forKey: SpiderGenesisPolicy.profileKey(account: account))
        return updated
    }

    /// Genesis may edit a name *draft*. The certified network identity is still
    /// obtained only from the verified registry, never from this profile.
    static func saveGenesis(account: String, expected: SpiderGenesisPolicy.Profile,
                            draft: SpiderGenesisPolicy.Profile,
                            defaults: UserDefaults = .standard) throws -> SpiderGenesisPolicy.Profile {
        guard draft.name.count <= maxName, draft.bio.count <= maxBio, draft.domain.count <= 64,
              draft.name.utf8.count <= 2048, draft.bio.utf8.count <= 8192,
              draft.domain.utf8.count <= 512 else { throw Failure.invalid }
        guard try read(account: account, defaults: defaults) == expected else { throw Failure.conflict }
        let encoded = try JSONEncoder().encode(draft)
        guard encoded.count <= 16_384 else { throw Failure.invalid }
        defaults.set(encoded, forKey: SpiderGenesisPolicy.profileKey(account: account))
        return draft
    }

}
