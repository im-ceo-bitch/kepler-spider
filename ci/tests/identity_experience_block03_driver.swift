import Foundation

@main struct IdentityExperienceBlock03Driver {
    static func main() throws {
        let suite = "spyder.block03.tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("isolated test defaults unavailable") }
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Policy = SpyderIdentityProfilePolicy
        typealias Profile = SpiderGenesisPolicy.Profile
        let account = "existing-account", other = "another-account"
        let key = SpiderGenesisPolicy.profileKey(account: account)
        let old = Profile(name: "Aziz", domain: "aziz", bio: "Local")
        defaults.set(try JSONEncoder().encode(old), forKey: key)
        let migrated = try Policy.read(account: account, defaults: defaults)
        precondition(migrated == old)
        let saved = try Policy.save(account: account, expected: old, name: "  Aziz K. ", bio: " New bio  ", defaults: defaults)
        precondition(saved == Profile(name: "Aziz K.", domain: "aziz", bio: "New bio"))
        let reread = try Policy.read(account: account, defaults: defaults)
        let otherProfile = try Policy.read(account: other, defaults: defaults)
        precondition(reread == saved && otherProfile == Profile())
        let bytes = defaults.data(forKey: key)
        func reject(_ expected: Policy.Failure, _ run: () throws -> Void) {
            do { try run(); fatalError("expected failure") }
            catch { precondition((error as? Policy.Failure) == expected) }
        }
        reject(.conflict) { _ = try Policy.save(account: account, expected: old, name: "overwrite", bio: "", defaults: defaults) }
        reject(.invalid) { _ = try Policy.save(account: account, expected: saved, name: String(repeating: "a", count: 41), bio: "", defaults: defaults) }
        reject(.invalid) { _ = try Policy.save(account: account, expected: saved, name: "A", bio: String(repeating: "b", count: 161), defaults: defaults) }
        reject(.invalid) { _ = try Policy.read(account: "", defaults: defaults) }
        precondition(defaults.data(forKey: key) == bytes)
        defaults.set("unexpected type", forKey: key)
        reject(.corrupt) { _ = try Policy.read(account: account, defaults: defaults) }
        reject(.corrupt) { _ = try Policy.save(account: account, expected: Profile(), name: "A", bio: "", defaults: defaults) }
        precondition(defaults.string(forKey: key) == "unexpected type")
        let bad = Data([0xff, 0x00])
        defaults.set(bad, forKey: key)
        reject(.corrupt) { _ = try Policy.read(account: account, defaults: defaults) }
        precondition(defaults.data(forKey: key) == bad)
        let id = String(repeating: "a", count: 64)
        precondition(Policy.validIdentity(id))
        for invalid in ["", "../photo", String(repeating: "0", count: 64), String(repeating: "A", count: 64), id + "a"] {
            precondition(!Policy.validIdentity(invalid))
        }
        precondition(Policy.canPresentNetworkName(candidate: true, ready: true, active: true, localIdentity: id, providerIdentity: id))
        precondition(!Policy.canPresentNetworkName(candidate: false, ready: true, active: true, localIdentity: id, providerIdentity: id))
        precondition(!Policy.canPresentNetworkName(candidate: true, ready: false, active: true, localIdentity: id, providerIdentity: id))
        precondition(!Policy.canPresentNetworkName(candidate: true, ready: true, active: false, localIdentity: id, providerIdentity: id))
        precondition(!Policy.canPresentNetworkName(candidate: true, ready: true, active: true, localIdentity: id, providerIdentity: "other"))
        precondition(!Policy.canPresentNetworkName(candidate: true, ready: true, active: true, localIdentity: nil, providerIdentity: nil))
        for (language, expected) in [("ru-RU","ru"),("RU_ru","ru"),("uz-Latn-UZ","uz"),("UZ_uz","uz"),("en-US","en"),("ar","en")] {
            precondition(SpiderGenesisPolicy.language(for: language) == expected)
        }
        print("PASS: profile migration, conflict, account isolation, network name and language policies")
    }
}
