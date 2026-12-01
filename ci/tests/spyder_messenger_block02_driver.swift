import Foundation

@main
struct SpyderMessengerBlock02Driver {
    static func main() {
        let suite = "spyder.messenger.block02.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = SpyderMessengerFolder(name: "Работа", peers: ["peer-1", "peer-2"])
        let server = "https://spyder.example"
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message); count += 1
        }
        check(SpyderMessengerFolderStore.save([folder], persona: "alice", server: server, defaults: defaults), "save")
        check(SpyderMessengerFolderStore.load(persona: "alice", server: server, defaults: defaults) == [folder], "round trip")
        check(SpyderMessengerFolderStore.load(persona: "bob", server: server, defaults: defaults).isEmpty, "persona isolation")
        check(SpyderMessengerFolderStore.load(persona: "alice", server: "https://other.example", defaults: defaults).isEmpty, "server isolation")
        check(SpyderMessengerFolderStore.key(persona: nil, server: server) == nil, "no anonymous scope")
        check(SpyderMessengerFolderStore.key(persona: "alice", server: "") == nil, "no empty server")
        check(!SpyderMessengerFolderStore.save([folder], persona: nil, server: server, defaults: defaults), "reject anonymous save")
        check(!SpyderMessengerFolderStore.save([folder, folder], persona: "alice", server: server, defaults: defaults), "reject duplicate IDs")
        check(!SpyderMessengerFolderStore.save([SpyderMessengerFolder(name: "  ", peers: [])], persona: "alice", server: server, defaults: defaults), "reject blank name")
        check(!SpyderMessengerFolderStore.save([SpyderMessengerFolder(name: String(repeating: "a", count: 33), peers: [])], persona: "alice", server: server, defaults: defaults), "reject long name")
        check(!SpyderMessengerFolderStore.save((0..<21).map { SpyderMessengerFolder(name: "Folder \($0)", peers: []) }, persona: "alice", server: server, defaults: defaults), "limit folders")
        check(SpyderMessengerFolderStore.load(persona: "alice", server: server, defaults: defaults) == [folder], "failed save preserves data")
        check(SpyderMessengerFilter.all.includes(peer: "p", unread: 0, pinned: false, folders: []), "all")
        check(SpyderMessengerFilter.unread.includes(peer: "p", unread: 2, pinned: false, folders: []), "unread")
        check(!SpyderMessengerFilter.unread.includes(peer: "p", unread: 0, pinned: true, folders: []), "read excluded")
        check(SpyderMessengerFilter.pinned.includes(peer: "p", unread: 0, pinned: true, folders: []), "pinned")
        check(SpyderMessengerFilter.folder(folder.id).includes(peer: "peer-1", unread: 0, pinned: false, folders: [folder]), "folder member")
        check(!SpyderMessengerFilter.folder(folder.id).includes(peer: "peer-3", unread: 1, pinned: true, folders: [folder]), "folder nonmember")
        check(!SpyderMessengerFilter.folder(UUID()).includes(peer: "peer-1", unread: 1, pinned: true, folders: [folder]), "missing folder")
        check(SpyderMessengerTimeline.date("2026-12-01T09:00:00Z") != nil, "ISO basic")
        check(SpyderMessengerTimeline.date("2026-12-01T09:00:00.123Z") != nil, "ISO fractional")
        check(SpyderMessengerTimeline.date("invalid") == nil, "invalid date")
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        check(SpyderMessengerTimeline.day("2026-12-01T09:00:00Z", calendar: calendar) == SpyderMessengerTimeline.day("2026-12-01T23:59:59Z", calendar: calendar), "same day")
        check(SpyderMessengerTimeline.day("2026-12-01T23:59:59Z", calendar: calendar) != SpyderMessengerTimeline.day("2026-12-02T00:00:00Z", calendar: calendar), "day boundary")
        check(SpyderMessengerTimeline.matches("Привет", query: "  ПРИВЕТ ", verified: true), "case insensitive search")
        check(!SpyderMessengerTimeline.matches("Привет", query: "привет", verified: false), "unverified excluded")
        check(!SpyderMessengerTimeline.matches("Привет", query: "  ", verified: true), "empty query")
        check(SpyderMessengerTimeline.isWebLink(URL(string: "https://example.com/a")!), "https")
        check(SpyderMessengerTimeline.isWebLink(URL(string: "http://example.com")!), "http")
        check(!SpyderMessengerTimeline.isWebLink(URL(string: "spyder://invite?code=abc")!), "custom scheme blocked")
        check(!SpyderMessengerTimeline.isWebLink(URL(string: "javascript:alert(1)")!), "javascript blocked")
        check(!SpyderMessengerTimeline.isWebLink(URL(string: "https://name:password@example.com")!), "credentials blocked")
        check(!SpyderMessengerTimeline.isWebLink(URL(string: "file:///tmp/foo")!), "file blocked")
        check(!SpyderMessengerTimeline.isWebLink(URL(string: "relative/path")!), "relative blocked")
        check(SpyderMessengerFolderStore.save([], persona: "alice", server: server, defaults: defaults), "delete folder")
        check(SpyderMessengerFolderStore.load(persona: "alice", server: server, defaults: defaults).isEmpty, "deletion persists")
        print("\(count) executable Foundation assertions passed")
    }
}
