// Link directly against the Rust static library, without NativeHostBridgeStub.c.
// Uses only a checked-in devnet trust fixture and disposable local credentials.
import Foundation

@main struct NativeHostRevisionIntegration {
    static func main() async throws {
        let fixture = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let trust = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try JSONSerialization.data(withJSONObject: [
            "anchor": trust["anchor"]!, "validators": trust["validators"]!,
            "checkpoint": NSNull(), "database": root.appendingPathComponent("test.sqlite").path,
            "max_age_ms": 60_000, "max_future_ms": 1_000, "min_height": 0
        ])
        let keys = try SpyderMessengerKeyMaterial.generate()
        func open() async throws -> SpyderNativeHost {
            try await SpyderNativeHost.open(config: config,
                storageKey: SpyderMessengerKeyMaterial.bytes(keys.storage_key, max: 32),
                transportKey: SpyderMessengerKeyMaterial.bytes(keys.transport_key, max: 512),
                persistCheckpoint: { _ in throw SpyderNativeHost.Failure.rejected })
        }
        func pin(_ value: Bool) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "op": "change_local_chat", "handle": String(repeating: "a", count: 64),
                "change": ["kind": "pin", "value": value] as [String: Any]
            ])
        }
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(30))
            preconditionFailure("Rust callback timed out")
        }
        defer { watchdog.cancel() }
        let host = try await open()
        var stream = host.revisions().makeAsyncIterator()
        let clock = ContinuousClock()
        var samples: [Double] = []
        var last: UInt64 = 0
        for index in 0..<100 {
            let command = try pin(index.isMultiple(of: 2))
            let start = clock.now
            _ = try await host.command(command)
            guard let revision = await stream.next(), revision > last else {
                preconditionFailure("Missing or stale revision")
            }
            let time = start.duration(to: clock.now).components
            samples.append(Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15)
            last = revision
        }
        await host.close()
        let end = await stream.next()
        precondition(end == nil)
        let second = try await open()
        var next = second.revisions().makeAsyncIterator()
        _ = try await second.command(pin(true))
        let fresh = await next.next()
        precondition(fresh != nil && fresh! < last)
        await second.close()
        samples.sort()
        print("PASS 100 local pin commits + observed revisions (ms), p50", samples[49], "p95", samples[94])
        print("PASS database reopened with independent revision stream")
    }
}
