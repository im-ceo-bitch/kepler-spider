import Foundation
// Linux-only stand-in for the iOS repository error; tests the real binding source.
enum SpyderIDFailure: Error { case identityMismatch }
@main struct Driver {
    static func main() throws {
        let suite = "spyder.binding.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = SpyderPersonalBinding(accountID: "root", identityID: String(repeating: "a", count: 64))
        let other = SpyderPersonalBinding(accountID: "other", identityID: String(repeating: "b", count: 64))
        let empty = try SpyderPersonalBinding.read(defaults: defaults); precondition(empty == nil)
        try root.persist(defaults: defaults)
        let readback = try SpyderPersonalBinding.read(defaults: defaults); precondition(readback == root)
        try root.persist(defaults: defaults)
        do { try other.persist(defaults: defaults); fatalError("owner replaced") } catch SpyderIDFailure.identityMismatch {}
        let stable = try SpyderPersonalBinding.candidates(accounts: ["other", "root"], saved: root, hasExistingOwner: true)
        precondition(stable == ["root"])
        let order = try SpyderPersonalBinding.candidates(accounts: ["legacy", "root", "other"], saved: nil, hasExistingOwner: false)
        precondition(order == ["legacy", "root", "other"])
        do { _ = try SpyderPersonalBinding.candidates(accounts: ["other"], saved: root, hasExistingOwner: true); fatalError("missing owner replaced") } catch SpyderIDFailure.identityMismatch {}
        defaults.set(Data([0xff]), forKey: "spyder.personal.root-binding.v1")
        do { try other.persist(defaults: defaults); fatalError("corruption replaced") } catch SpyderIDFailure.identityMismatch {}
        print("PASS Spyder personal binding: stable root, add-only metadata, missing root and corruption rejection")
    }
}
