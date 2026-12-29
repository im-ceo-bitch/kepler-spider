// Link against the Rust static library, using disposable credentials only.
// Exercises the Keychain policy through in-memory reads and add-only writes.
import Foundation

@main struct KeyLifecycleTests {
    typealias Material = SpyderMessengerKeyMaterial
    private enum StoreError: Error { case unavailable, duplicate }

    private static func reject(_ record: Data) throws {
        do {
            _ = try Material.open(allowCreate: true, databaseExists: false,
                                  read: { record }, insert: { _ in preconditionFailure("Replaced unreadable credentials") })
            preconditionFailure("Invalid record accepted")
        } catch Material.Failure.invalid {}
    }

    private static func testRecord() throws {
        var record: Data?
        let fresh = try Material.open(allowCreate: true, databaseExists: false, read: { nil }, insert: {
            precondition(record == nil)
            record = $0
        })
        guard let saved = record else { preconditionFailure("No credentials persisted") }
        let restored = try Material.open(allowCreate: false, databaseExists: true,
                                         read: { saved }, insert: { _ in preconditionFailure("Modified credentials") })
        precondition(fresh.signal_key == restored.signal_key && fresh.storage_key == restored.storage_key &&
                     fresh.transport_key == restored.transport_key && fresh.signal_identity == restored.signal_identity &&
                     fresh.transport_public_key == restored.transport_public_key)
        var log = ""
        dump(restored, to: &log)
        log += String(describing: restored) + String(reflecting: restored)
        for value in [fresh.signal_key, fresh.storage_key, fresh.transport_key] {
            precondition(!log.contains(value))
        }
        let fields = try JSONDecoder().decode([String:String].self, from: saved)
        for (key, original) in fields {
            for replacement in ["", "01", "X0", "abc", String(repeating: "0", count: original.utf8.count),
                                String(repeating: "a", count: 1026)] {
                var altered = fields
                altered[key] = replacement
                try reject(JSONEncoder().encode(altered))
            }
        }
        let second = try Material.generate()
        let unrelated = try JSONDecoder().decode([String:String].self, from: JSONEncoder().encode(second))
        for field in ["transport_key", "transport_public_key", "signal_key", "signal_identity"] {
            var mixed = fields
            mixed[field] = unrelated[field]
            try reject(JSONEncoder().encode(mixed))
        }
        var extra = fields
        extra["unexpected"] = "01"
        try reject(JSONEncoder().encode(extra))
        let repeated = Data(#"{"storage_key":""#.utf8) + Data(fresh.storage_key.utf8) + Data(#"","#.utf8) + saved.dropFirst()
        try reject(repeated)
        try reject(Data())
        try reject(Data(repeating: 0x20, count: Material.recordLimit + 1))
        let bytes = try Material.bytes("00ff", max: Int.max)
        precondition(bytes == Data([0, 255]))
        print("PASS native key generation, v1 round trip, diagnostics and malformed records")
    }

    private static func testAddOnly() throws {
        for (create, exists) in [(false,false), (true,true), (false,true)] {
            do {
                _ = try Material.open(allowCreate: create, databaseExists: exists, read: { nil },
                                      insert: { _ in preconditionFailure("Unexpected creation") })
                preconditionFailure("Missing material accepted")
            } catch Material.Failure.missing {}
        }
        do {
            _ = try Material.open(allowCreate: true, databaseExists: false, read: { throw StoreError.unavailable },
                                  insert: { _ in preconditionFailure("Read error triggered creation") })
            preconditionFailure("Storage error ignored")
        } catch StoreError.unavailable {}
        do {
            _ = try Material.open(allowCreate: true, databaseExists: false, read: { nil },
                                  insert: { _ in throw StoreError.duplicate })
            preconditionFailure("Returned unsaved credentials")
        } catch StoreError.duplicate {}
        print("PASS first-create permission, existing database, read failure and concurrent insert refusal")
    }

    private static func testCancellation() async {
        for duringWrite in [false, true] {
            let safe = await Task.detached {
                var inserted = false
                do {
                    _ = try Material.open(allowCreate: true, databaseExists: false, read: {
                        if !duringWrite { withUnsafeCurrentTask { $0?.cancel() } }
                        return nil
                    }, insert: { _ in
                        inserted = true
                        withUnsafeCurrentTask { $0?.cancel() }
                    })
                    return false
                } catch is CancellationError {
                    return inserted == duringWrite
                } catch { return false }
            }.value
            precondition(safe)
        }
        print("PASS cancelled Keychain operations withhold credentials")
    }

    static func main() async throws {
        try testRecord()
        try testAddOnly()
        await testCancellation()
    }
}
