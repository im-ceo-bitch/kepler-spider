import Foundation
#if canImport(Network)
import Network
#endif

enum SpyderPath: Equatable, Sendable {
    case offline, connected(Int)

    // Only transient capabilities. No network name, address or device identifier.
    static func route(wifi: Bool, cellular: Bool, ethernet: Bool, other: Bool,
                      loopback: Bool, ipv4: Bool, ipv6: Bool) -> Self {
        let flags = [wifi, cellular, ethernet, other, loopback, ipv4, ipv6]
        return .connected(flags.enumerated().reduce(0) { bits, entry in
            entry.element ? bits | (1 << entry.offset) : bits
        })
    }
}

/// Path availability permits a retry. It never establishes peer presence or delivery.
struct SpyderPathChanges {
    private var current: SpyderPath?
    mutating func observe(_ next: SpyderPath, running: Bool) -> Bool {
        defer { current = next }
        guard next != current, next != .offline else { return false }
        return running || current != nil
    }
    #if canImport(Network)
    static func events() -> AsyncStream<SpyderPath> {
        AsyncStream(bufferingPolicy: .bufferingNewest(4)) { continuation in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                guard path.status == .satisfied else { continuation.yield(.offline); return }
                continuation.yield(.route(wifi: path.usesInterfaceType(.wifi),
                                          cellular: path.usesInterfaceType(.cellular),
                                          ethernet: path.usesInterfaceType(.wiredEthernet),
                                          other: path.usesInterfaceType(.other),
                                          loopback: path.usesInterfaceType(.loopback),
                                          ipv4: path.supportsIPv4, ipv6: path.supportsIPv6))
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.spyder.messenger.path", qos: .utility))
        }
    }
    #endif
}

/// Consume path events without waiting for I/O. Keep at most one trailing
/// wake for the newest route. The provider owns separate transport and push work.
@MainActor final class SpyderRecoveryWorker {
    typealias Action = @MainActor () async -> Void
    private var active: Task<Void, Never>?
    private var pending: Action?

    func submit(_ action: @escaping Action) {
        guard !Task.isCancelled else { return }
        pending = action
        if active == nil { start() }
    }

    func cancel() {
        pending = nil
        active?.cancel()
    }

    private func start() {
        active = Task { [weak self] in
            while !Task.isCancelled, let self, let action = self.pending {
                self.pending = nil
                await action()
            }
            guard let self else { return }
            self.active = nil
            // A fresh path can arrive before a cancelled native command returns.
            // Never overlap it or let the cancelled task consume the new wake.
            if self.pending != nil { self.start() }
        }
    }
}

struct SpyderPushOpen {
    static let preference = "spyder.messenger.push.optin.v2"
    // Presentation, mailbox reads and navigation are independent. Keep only
    // timestamps, never notification bodies or an unverified contact ID.
    private var requested: Date?
    private var wake: Date?
    private var recent: [(stamp: Date, time: Date)] = []
    private static func valid(_ time: Date?, _ now: Date) -> Bool {
        guard let time else { return false }
        return (0..<120).contains(now.timeIntervalSince(time))
    }
    func hasTap(at now: Date = Date()) -> Bool { Self.valid(requested, now) }

    // iOS may report the same alert at presentation and again on a user tap.
    // A repeated tap must still be able to open the inbox, independently of I/O.
    @discardableResult mutating func signal(delivered: Date, at now: Date = Date()) -> Bool {
        recent.removeAll { !Self.valid($0.time, now) }
        guard !recent.contains(where: { $0.stamp == delivered }) else { return false }
        if recent.count == 16 { recent.removeFirst() }
        recent.append((delivered, now))
        wake = now
        return true
    }
    mutating func receive(at date: Date = Date()) { requested = date }
    mutating func clearTap() { requested = nil }
    mutating func clear() { self = Self() }

    mutating func takeWake(ready: @autoclosure () -> Bool, at now: Date = Date()) -> Bool {
        guard Self.valid(wake, now) else { wake = nil; return false }
        guard ready() else { return false }
        wake = nil
        return true
    }
    mutating func take(allowed: Bool, ready: Bool, at now: Date = Date()) -> Bool {
        guard allowed, hasTap(at: now) else { clearTap(); return false }
        guard ready else { return false }
        clearTap()
        return true
    }
    /// A generic APNs wake can be a receipt or any of several mailboxes.
    /// Never infer an author or open a URL from a remote notification.
    static func accepts(_ payload: [AnyHashable: Any]) -> Bool {
        guard payload.count == 2, payload["spyder_event"] as? String == "messenger_v2",
              let aps = payload["aps"] as? [String: Any],
              Set(aps.keys).isSubset(of: ["alert", "sound"]),
              aps["sound"] == nil || aps["sound"] as? String == "default",
              let alert = aps["alert"] as? [String: String],
              Set(alert.keys).isSubset(of: ["title", "loc-key"]),
              alert["title"] == nil || alert["title"] == "Spider Messenger" else { return false }
        return alert["loc-key"] == "SPIDER_PUSH_GENERIC_BODY"
    }
}

/// A missing APNs callback has no server receipt to schedule against. Retry
/// separately, with a bounded interval. A working subscription uses its lease.
struct SpyderPushCadence {
    private var callbacks = 0
    mutating func requested() { callbacks = min(6, callbacks + 1) }
    mutating func reset() { callbacks = 0 }
    func delay(enabled: Bool, token: Bool, server: TimeInterval?) -> TimeInterval? {
        guard enabled && !token else { return server }
        let next = [15.0, 15, 30, 60, 120, 240, 300][callbacks]
        return max(next, server ?? 0)
    }
}

/// Only the waiting interval is replaced. A lease update must never cancel
/// itself by changing state, nor execute in a later wallet session.
@MainActor final class SpyderPushTimer {
    typealias Pause = @Sendable (Duration) async throws -> Void
    private let sleep: Pause
    private var timer: Task<Void, Never>?
    init(sleep: @escaping Pause = { try await Task.sleep(for: $0) }) { self.sleep = sleep }
    func cancel() { timer?.cancel(); timer = nil }
    func arm(after delay: TimeInterval?, perform: @escaping @MainActor () async -> Void) {
        cancel()
        guard let delay, delay.isFinite, delay > 0 else { return }
        timer = Task { [weak self, sleep] in
            do { try await sleep(.seconds(min(delay, 21600))) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            await perform()
        }
    }
    deinit { timer?.cancel() }
}
