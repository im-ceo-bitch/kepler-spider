import Foundation

/// Use an in-memory grant and a controlled, deliberately uncancellable sender.
/// No Keychain, Apple servers, credentials or wall-clock sleeps are required.
@MainActor private final class MemoryGrant: SpyderPushStorage {
    var value: SpyderPushRecord?
    var blocked = false
    func read() throws -> SpyderPushRecord? { value }
    func write(_ record: SpyderPushRecord?) throws {
        if blocked { throw SpyderPushFailure.storage }
        value = record
    }
}

private actor Gateway {
    var requests: [SpyderPushRequest] = []
    private var failures: [SpyderPushFailure] = []
    private var pauseNext = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var expiration: Int64 = 1_800_604_800_000

    func fail(_ values: [SpyderPushFailure]) { failures = values }
    func hold() { pauseNext = true }
    func blocked() -> Bool { waiting != nil }
    func release() { waiting?.resume(); waiting = nil }
    func expires(_ ms: Int64) { expiration = ms }

    func post(_ message: SpyderPushRequest) async throws -> SpyderPushReceipt {
        requests.append(message)
        if pauseNext {
            pauseNext = false
            await withCheckedContinuation { waiting = $0 }
        }
        if !failures.isEmpty { throw failures.removeFirst() }
        let enabled = message.token != nil
        return .init(version: 1, sequence: message.sequence, active: enabled, routes: enabled ? 1 : 0,
                     expires_ms: enabled ? expiration : 0)
    }
}

@main @MainActor private enum PushSubscriptionLifecycleTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let token = Data(repeating: 0x2b, count: 32)
    static let other = Data(repeating: 0x87, count: 32)
    static let owner = String(repeating: "a", count: 64)
    static let build = SpyderPushConfiguration(push_origin: "https://push.example.org", push_environment: "sandbox")
    static let grant = SpyderPushGrant(version: 1, owner: owner, secret: String(repeating: "b", count: 64),
                                       environment: build.push_environment, origin: build.push_origin)

    static func client(_ store: MemoryGrant, _ gateway: Gateway) -> SpyderPushDelivery {
        // An opaque marker for the two disposable test tokens. Real Apple builds
        // bind the marker to both the grant and APNs callback with CryptoKit.
        SpyderPushDelivery(build: build, storage: store, marker: { grant, token in
            Data([grant.secret.utf8.first!, token.first! ^ 0xff])
        }, send: { message, _, _ in try await gateway.post(message) })
    }
    static func start(_ store: MemoryGrant, _ gateway: Gateway) throws -> SpyderPushDelivery {
        let delivery = client(store, gateway)
        precondition(delivery.nextSyncInterval(now: now) == nil)
        try delivery.install(JSONEncoder().encode(grant), owner: owner)
        try delivery.allow(owner: owner)
        precondition(delivery.nextSyncInterval(now: now) == nil)
        return delivery
    }
    static func waitForPause(_ gateway: Gateway) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await gateway.blocked()) {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }
    static func confirmed(_ delivery: SpyderPushDelivery, sequence: Int64) {
        guard case .confirmed(let reply) = delivery.state, reply.sequence == sequence
        else { preconditionFailure("Unexpected subscription state") }
    }
    static func reject(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Unexpected acceptance") } catch {}
    }

    static func reuseAndRenewal() async throws {
        let store = MemoryGrant(), gateway = Gateway()
        let delivery = try start(store, gateway)
        await delivery.sync(owner: owner, enabled: true, token: token, now: now)
        confirmed(delivery, sequence: 1)
        precondition(delivery.nextSyncInterval(now: now) == 21_600)
        delivery.lock()
        precondition(delivery.state == .setup)
        await delivery.sync(owner: owner, enabled: true, token: nil, now: now)
        precondition(delivery.state == .waitingToken)
        await delivery.sync(owner: owner, enabled: true, token: token, now: now.addingTimeInterval(60))
        confirmed(delivery, sequence: 1)
        delivery.lock()
        await delivery.sync(owner: owner, enabled: true, token: token, now: now.addingTimeInterval(301))
        confirmed(delivery, sequence: 2)
        delivery.lock()
        await delivery.sync(owner: owner, enabled: true, token: other, now: now.addingTimeInterval(302))
        confirmed(delivery, sequence: 3)
        let resumed = client(store, gateway)
        await resumed.sync(owner: owner, enabled: true, token: other, now: now.addingTimeInterval(303))
        confirmed(resumed, sequence: 4)
        await gateway.expires(1_800_000_330_000)
        await resumed.sync(owner: owner, enabled: true, token: other, force: true, now: now.addingTimeInterval(305))
        precondition(resumed.nextSyncInterval(now: now.addingTimeInterval(305)) == 25)
        await resumed.sync(owner: owner, enabled: true, token: other, now: now.addingTimeInterval(330))
        precondition(resumed.state == .unavailable)
        let log = await gateway.requests
        precondition(log.map(\.sequence) == [1,2,3,4,5,6])
        print("PASS consent and token required after lock, short unlock reuse, rotation, restart, renewal and expiry")
    }

    static func lockAndRotation() async throws {
        let store = MemoryGrant(), gateway = Gateway()
        let delivery = try start(store, gateway)
        await gateway.hold()
        let first = Task { await delivery.sync(owner: owner, enabled: true, token: token, now: now) }
        await waitForPause(gateway)
        precondition(delivery.nextSyncInterval(now: now) == 20)
        await delivery.sync(owner: owner, enabled: true, token: token, force: true, now: now)
        precondition(store.value?.sequence == 1)
        await delivery.sync(owner: owner, enabled: true, token: other, now: now)
        await gateway.release()
        await first.value
        confirmed(delivery, sequence: 2)
        await gateway.hold()
        let refresh = Task { await delivery.sync(owner: owner, enabled: true, token: token, now: now) }
        await waitForPause(gateway)
        delivery.lock()
        await gateway.release()
        await refresh.value
        precondition(delivery.state == .setup && store.value?.sequence == 3)
        await gateway.hold()
        let revoke = Task { await delivery.sync(owner: owner, enabled: false, token: nil, now: now) }
        await waitForPause(gateway)
        precondition(delivery.state == .revoking && delivery.nextSyncInterval(now: now) == 20)
        try delivery.allow(owner: owner)
        await delivery.sync(owner: owner, enabled: true, token: other, now: now)
        await gateway.release()
        await revoke.value
        confirmed(delivery, sequence: 5)
        precondition(store.value?.consent == true && store.value?.mayBeActive == true)
        print("PASS single flight, uncancellable token rotation, wallet lock and opt-in during delayed revoke")
    }

    static func recover() async throws {
        let store = MemoryGrant(), gateway = Gateway()
        let delivery = try start(store, gateway)
        await gateway.fail([.stale(4), .stale(8), .unavailable])
        await delivery.sync(owner: owner, enabled: true, token: token, now: now)
        precondition(delivery.state == .unavailable && store.value?.sequence == 8)
        precondition(delivery.nextSyncInterval(now: now) == 20)
        await delivery.sync(owner: owner, enabled: true, token: token, now: now.addingTimeInterval(19))
        precondition(store.value?.sequence == 8)
        await delivery.sync(owner: owner, enabled: true, token: token, now: now.addingTimeInterval(20))
        precondition(delivery.nextSyncInterval(now: now.addingTimeInterval(20)) == 40)
        await delivery.sync(owner: owner, enabled: true, token: other, now: now.addingTimeInterval(21))
        confirmed(delivery, sequence: 10)
        await gateway.fail([.unavailable])
        await delivery.sync(owner: owner, enabled: false, token: nil, now: now.addingTimeInterval(22))
        precondition(delivery.state == .revokePending && store.value?.consent == false)
        precondition(delivery.nextSyncInterval(now: now.addingTimeInterval(22)) == 20)
        reject { try delivery.remove(owner: owner) }
        let restarted = client(store, gateway)
        await restarted.sync(owner: owner, enabled: true, token: token, now: now.addingTimeInterval(23))
        precondition(restarted.state == .disabled && restarted.nextSyncInterval(now: now) == nil)
        let log = await gateway.requests
        precondition(log.map(\.sequence) == [1,5,9,10,11,12] && log.last?.token == nil)
        print("PASS bounded conflicts, durable cursor, retry deadlines and interrupted opt-out recovery")
    }

    static func storageChanges() async throws {
        let store = MemoryGrant(), gateway = Gateway()
        let delivery = try start(store, gateway)
        await gateway.hold()
        let attempt = Task { await delivery.sync(owner: owner, enabled: true, token: token, now: now) }
        await waitForPause(gateway)
        store.value?.consent = false
        await gateway.release()
        await attempt.value
        precondition(delivery.state == .storage && store.value?.consent == false)
        precondition(delivery.nextSyncInterval(now: now) == 30)
        await gateway.hold()
        let disable = Task { await delivery.sync(owner: owner, enabled: false, token: nil, now: now) }
        await waitForPause(gateway)
        store.blocked = true
        await gateway.release()
        await disable.value
        precondition(delivery.state == .storage && store.value?.mayBeActive == true)
        store.blocked = false
        await delivery.sync(owner: owner, enabled: false, token: nil, now: now)
        precondition(delivery.state == .disabled && store.value?.mayBeActive == false)
        try delivery.allow(owner: owner)
        delivery.changed = { [weak delivery] state in if state == .connecting { delivery?.lock() } }
        let previous = store.value
        await delivery.sync(owner: owner, enabled: true, token: token, now: now)
        precondition(delivery.state == .setup && store.value == previous)
        print("PASS changed consent, failed storage after revoke and synchronous lock before dispatch")
    }

    static func boundaries() throws {
        var record = SpyderPushRecord(grant: grant)
        _ = try record.reserve(enabled: true)
        let message = try SpyderPushRequest(record: record, token: token)
        let dump = String(reflecting: grant) + String(reflecting: record) + String(reflecting: message)
        precondition(!dump.contains(grant.secret) && !dump.contains(message.token!))
        let encoded = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        precondition(!encoded.contains(message.token!) && !encoded.contains(token.base64EncodedString()))
        reject { _ = try SpyderPushRequest(record: record, token: Data(repeating: 0, count: 32)) }
        let json = try JSONEncoder().encode(grant)
        let duplicate = Data(#"{"version":1,"#.utf8) + json.dropFirst()
        reject { _ = try SpyderPushGrant.read(duplicate, owner: owner, build: build) }
        for raw in [
            #"{"version":1,"sequence":1,"active":true,"routes":129,"expires_ms":1800000010000}"#,
            #"{"version":1,"sequence":1,"active":true,"routes":1,"routes":2,"expires_ms":1800000010000}"#,
            #"{"version":1,"sequence":1,"active":true,"routes":1,"expires_ms":1800000010000,"sender":"x"}"#
        ] {
            reject { _ = try SpyderPushReceipt.checked(status: 200, body: Data(raw.utf8), request: message, now: 1_800_000_000_000) }
        }
        print("PASS private diagnostics, no persisted token, strict grants and response envelopes")
    }

    static func main() async throws {
        try boundaries()
        try await reuseAndRenewal()
        try await lockAndRotation()
        try await recover()
        try await storageChanges()
    }
}
