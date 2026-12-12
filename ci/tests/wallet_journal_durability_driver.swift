import Foundation

@main
struct WalletJournalDurabilityDriver {
    static func check(_ condition: @autoclosure () throws -> Bool) throws {
        guard try condition() else { fatalError("journal durability check failed") }
    }
    static func rejects(_ body: () throws -> Void) {
        do { try body(); fatalError("unsafe journal state accepted") }
        catch { }
    }
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("journal.json")
        let sentinel = file.appendingPathExtension("initialized")
        let value = Data("[]".utf8)
        try check(try WalletJournalDurability.read(file) == nil)
        try WalletJournalDurability.write(value, to: file)
        try check(try WalletJournalDurability.read(file) == value)
        try check(FileManager.default.fileExists(atPath: sentinel.path))
        try WalletJournalDurability.write(Data("[1]".utf8), to: file)
        try check(try WalletJournalDurability.read(file) == Data("[1]".utf8))
        try FileManager.default.removeItem(at: file)
        rejects { _ = try WalletJournalDurability.read(file) }
        rejects { try WalletJournalDurability.write(value, to: file) }
        // A different scope must not be blocked by the lost journal.
        let legacy = dir.appendingPathComponent("legacy.json")
        try value.write(to: legacy)
        try check(try WalletJournalDurability.read(legacy) == value)
        try WalletJournalDurability.adoptValidated(legacy)
        try FileManager.default.removeItem(at: legacy)
        rejects { _ = try WalletJournalDurability.read(legacy) }
        // A malformed marker must not be interpreted as first use.
        try Data("broken".utf8).write(to: sentinel)
        rejects { _ = try WalletJournalDurability.read(file) }
        rejects { try WalletJournalDurability.write(value, to: file) }
        print("PASS initialized, atomic updates, missing files, legacy adoption, corrupt sentinel")
    }
}
