import Foundation
@main struct NativeHostBridgeTests {
    static func main() async throws {
        typealias H = SpyderNativeHost
        func open(_ writer: @escaping @Sendable (Data) throws -> Void) async throws -> H {
            try await H.open(config: Data([1]), storageKey: Data(repeating: 1, count: 32), transportKey: Data([1]), persistCheckpoint: writer)
        }
        let host = try await open { data in
            guard data == Data([1,2,3]) else { throw H.Failure.invalidInput }
        }
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(10))
            preconditionFailure("Host revision stream stalled")
        }
        defer { watchdog.cancel() }
        let other = try await open { _ in }
        var first = host.revisions().makeAsyncIterator()
        var second = host.revisions().makeAsyncIterator()
        var isolated = other.revisions().makeAsyncIterator()
        _ = try await host.command(Data("burst".utf8))
        let newest = await first.next()
        precondition(newest == 10_000)
        _ = try await host.command(Data("burst".utf8))
        let latest = await first.next(), paused = await second.next()
        precondition(latest == 20_000 && paused == latest)
        // A final callback is issued inside the C close double. Neither it
        // nor the other host's burst may reach this observer.
        await other.close()
        let ended = await isolated.next()
        precondition(ended == nil)
        let ok = try await host.command(Data("ok".utf8))
        precondition(!ok.isEmpty)
        _ = try await host.command(Data("checkpoint".utf8))
        do { _ = try await host.command(Data()); preconditionFailure() } catch H.Failure.invalidInput {}
        do { _ = try await host.command(Data("reject".utf8)); preconditionFailure() } catch H.Failure.rejected {}
        do { _ = try await host.command(Data("malformed".utf8)); preconditionFailure() } catch H.Failure.malformed {}
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 { group.addTask { (try? await host.command(Data("ok".utf8))) != nil } }
            for await result in group { precondition(result) }
        }
        // A retained reply must remain unchanged across
        // malformed, rejected or concurrent commands.
        precondition(String(decoding: ok, as: UTF8.self) == #"{"ok":true,"value":1}"#)
        await host.close(); await host.close()
        var late = host.revisions().makeAsyncIterator()
        let endA = await first.next(), endB = await second.next(), endLate = await late.next()
        precondition(endA == nil && endB == nil && endLate == nil)
        print("PASS native bridge bounded revisions, isolated hosts, callback during close and late subscription")
        do { _ = try await host.command(Data("ok".utf8)); preconditionFailure() } catch H.Failure.closed {}
        let denied = try await open { _ in throw H.Failure.rejected }
        do { _ = try await denied.command(Data("checkpoint".utf8)); preconditionFailure() } catch H.Failure.rejected {}
        await denied.close()
        do { _ = try await H.open(config: Data([1]), storageKey: Data([1]), transportKey: Data([1]), persistCheckpoint: {_ in}); preconditionFailure() } catch H.Failure.invalidInput {}
        print("PASS native Swift bridge ABI double (not Rust integration)")
    }
}
