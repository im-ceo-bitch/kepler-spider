import Foundation
#if canImport(Network)
import Network
#endif

enum SpyderPath: Equatable, Sendable {
    case offline, connected(Int)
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
                let kinds: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet, .other, .loopback]
                let mask = kinds.enumerated().reduce(0) { bits, entry in
                    path.usesInterfaceType(entry.element) ? bits | (1 << entry.offset) : bits
                }
                continuation.yield(path.status == .satisfied ? .connected(mask) : .offline)
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "com.spyder.messenger.path", qos: .utility))
        }
    }
    #endif
}

struct SpyderPushOpen {
    static let preference = "spyder.messenger.push.optin.v2"
    private var requested: Date?
    mutating func receive(at date: Date = Date()) { requested = date }
    mutating func clear() { requested = nil }
    mutating func take(allowed: Bool, ready: Bool, at now: Date = Date()) -> Bool {
        guard allowed, let requested, (0..<120).contains(now.timeIntervalSince(requested)) else {
            clear()
            return false
        }
        guard ready else { return false }
        clear()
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
