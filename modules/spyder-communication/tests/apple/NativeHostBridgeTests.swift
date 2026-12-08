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
        await host.close(); await host.close()
        do { _ = try await host.command(Data("ok".utf8)); preconditionFailure() } catch H.Failure.closed {}
        let denied = try await open { _ in throw H.Failure.rejected }
        do { _ = try await denied.command(Data("checkpoint".utf8)); preconditionFailure() } catch H.Failure.rejected {}
        await denied.close()
        do { _ = try await H.open(config: Data([1]), storageKey: Data([1]), transportKey: Data([1]), persistCheckpoint: {_ in}); preconditionFailure() } catch H.Failure.invalidInput {}
        print("PASS native Swift bridge ABI double: 24 scenarios (not Rust integration)")
    }
}
