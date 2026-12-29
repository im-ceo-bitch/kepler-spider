import Foundation
import Dispatch
import SpyderCommunicationFFI

/// Native candidate transport. Explicit trusted configuration and checkpoint
/// writer required. No legacy account, wallet mnemonic, or payment keys.
/// All blocking C calls run on a private queue; a close joins the Rust worker.
public final class SpyderNativeHost: @unchecked Sendable {
    public enum Failure: Error { case invalidInput, startup, closed, rejected, bridge, malformed }
    private final class PersistBox: @unchecked Sendable {
        let save: @Sendable (Data) throws -> Void
        init(_ save: @escaping @Sendable (Data) throws -> Void) { self.save = save }
    }
    private static let persist: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<UInt8>?, Int) -> Int32 = { context, bytes, length in
        guard let context, let bytes, length > 0, length <= 16 * 1024 else { return 0 }
        let box = Unmanaged<PersistBox>.fromOpaque(context).takeUnretainedValue()
        do { try box.save(Data(bytes: bytes, count: length)); return 1 } catch { return 0 }
    }
    // This box is the only object the Rust event callback borrows. It owns
    // neither the native host nor the UI. Never take the bridge queue or call
    // a continuation under the lock (termination may run synchronously).
    private final class RevisionSource: @unchecked Sendable {
        private let lock = NSLock()
        private var listeners: [UUID: AsyncStream<UInt64>.Continuation] = [:]
        private var closed = false

        func subscribe() -> AsyncStream<UInt64> {
            let id = UUID()
            let (stream, continuation) = AsyncStream<UInt64>.makeStream(bufferingPolicy: .bufferingNewest(1))
            continuation.onTermination = { [weak self] _ in self?.remove(id) }
            lock.lock()
            let finished = closed
            if !finished { listeners[id] = continuation }
            lock.unlock()
            if finished { continuation.finish() }
            return stream
        }

        private func remove(_ id: UUID) {
            lock.lock()
            listeners[id] = nil
            lock.unlock()
        }

        func publish(_ revision: UInt64) {
            lock.lock()
            let targets = listeners.values
            lock.unlock()
            for target in targets { target.yield(revision) }
        }

        func finish() {
            lock.lock()
            closed = true
            let targets = listeners.values
            listeners.removeAll()
            lock.unlock()
            for target in targets { target.finish() }
        }
    }

    private let source = RevisionSource()
    private static let changed: @convention(c) (UnsafeMutableRawPointer?, UInt64) -> Void = { context, revision in
        guard let context else { return }
        Unmanaged<RevisionSource>.fromOpaque(context).takeUnretainedValue().publish(revision)
    }

    func revisions() -> AsyncStream<UInt64> { source.subscribe() }

    private let queue = DispatchQueue(label: "com.spyder.messenger.native")
    // Only the serial queue may access the pointer, except deinit, which
    // cannot overlap a queued operation because closures retain self.
    private var handle: OpaquePointer?
    private let checkpoint: PersistBox
    private init(checkpoint: PersistBox) { self.checkpoint = checkpoint }
    // Rust joins the worker before returning. Both borrowed callback contexts
    // must stay alive through that join, even during the final release.
    private func shutdown() {
        source.finish()
        if let handle {
            withExtendedLifetime((checkpoint, source)) { spyder_comm_host_close_v1(handle) }
            self.handle = nil
        }
    }
    deinit { shutdown() }

    /// The callback runs synchronously on the Rust worker. It must use trusted
    /// rollback-checked storage, and must never call the bridge recursively.
    /// Keys must be generated/stored by the trusted device enrollment layer.
    public static func open(config: Data, storageKey: Data, transportKey: Data,
                            persistCheckpoint: @escaping @Sendable (Data) throws -> Void) async throws -> SpyderNativeHost {
        guard !config.isEmpty, config.count <= 128 * 1024, storageKey.count == 32,
              !transportKey.isEmpty, transportKey.count <= 512 else { throw Failure.invalidInput }
        let host = SpyderNativeHost(checkpoint: PersistBox(persistCheckpoint))
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            host.queue.async {
                host.handle = config.withUnsafeBytes { c in
                    storageKey.withUnsafeBytes { k in
                        transportKey.withUnsafeBytes { t in
                            spyder_comm_host_open_with_events_v1(c.bindMemory(to: UInt8.self).baseAddress, c.count,
                                k.bindMemory(to: UInt8.self).baseAddress,
                                t.bindMemory(to: UInt8.self).baseAddress, t.count,
                                Self.persist, Unmanaged.passUnretained(host.checkpoint).toOpaque(),
                                Self.changed, Unmanaged.passUnretained(host.source).toOpaque())
                        }
                    }
                }
                if host.handle != nil { continuation.resume() } else { continuation.resume(throwing: Failure.startup) }
            }
        }
        return host
    }
    /// Do not retry a mutating operation after a lost response, except using its
    /// original client ID where the Rust contract explicitly allows this.
    public func command(_ data: Data) async throws -> Data {
        try await command(data, forwardPeerRejection: false)
    }

    // The directory adapter alone understands explicit install_peer rejection.
    // Never turn a timeout, invalid command or a different mutation into retry.
    static func isRejectedPeerInstall(request: Data, response: Data) -> Bool {
        struct Operation: Decodable { let op: String }
        struct Refusal: Decodable { let ok: Bool; let error: String }
        guard request.count <= 256 * 1024, response.count <= 1024,
              let refusal = try? JSONDecoder().decode(Refusal.self, from: response),
              !refusal.ok, refusal.error == "command rejected",
              let body = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
              Set(body.keys) == ["ok", "error"],
              let command = try? JSONDecoder().decode(Operation.self, from: request) else { return false }
        return command.op == "install_peer"
    }

    func command(_ data: Data, forwardPeerRejection: Bool) async throws -> Data {
        guard !data.isEmpty, data.count <= 48 * 1024 * 1024 else { throw Failure.invalidInput }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let handle else { continuation.resume(throwing: Failure.closed); return }
                var out = Data(count: 4 * 1024 * 1024)
                let count = data.withUnsafeBytes { input in
                    out.withUnsafeMutableBytes { output in
                        spyder_comm_host_command_v1(handle, input.bindMemory(to: UInt8.self).baseAddress,
                            input.count, output.bindMemory(to: UInt8.self).baseAddress, output.count)
                    }
                }
                guard count > 0, count <= out.count else { continuation.resume(throwing: Failure.bridge); return }
                out.count = count
                guard let json = (try? JSONSerialization.jsonObject(with: out)) as? [String: Any],
                      let ok = json["ok"] as? Bool else { continuation.resume(throwing: Failure.malformed); return }
                guard ok || (forwardPeerRejection && Self.isRejectedPeerInstall(request: data, response: out)) else {
                    continuation.resume(throwing: Failure.rejected)
                    return
                }
                continuation.resume(returning: out)
            }
        }
    }
    public func close() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                shutdown()
                continuation.resume()
            }
        }
    }
}
