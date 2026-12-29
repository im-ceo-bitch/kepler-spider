import Foundation

enum SpyderPushState: Equatable {
    case unconfigured, setup, disabled, waitingToken, connecting, revoking
    case confirmed(SpyderPushReceipt)
    case unavailable, revokePending, unrecognized, denied, rejected, storage, differentBuild
}

@MainActor protocol SpyderPushStorage {
    func read() throws -> SpyderPushRecord?
    func write(_ record: SpyderPushRecord?) throws
}

/// Single writer for the installation. A response from a former owner, a
/// previous token, or an older switch position cannot publish its result.
@MainActor final class SpyderPushDelivery {
    typealias Sender = @Sendable (SpyderPushRequest, SpyderPushGrant, SpyderPushConfiguration) async throws -> SpyderPushReceipt
    let build: SpyderPushConfiguration?
    private let storage: any SpyderPushStorage
    private let send: Sender
    private var job: Task<SpyderPushReceipt, Error>?
    private var operation = UUID()
    private var attemptedToken: Data?
    private var confirmedToken: Data?
    private var checkedOwner: String?
    private var retryAfter = Date.distantPast
    private var failures = 0
    private(set) var state: SpyderPushState
    var changed: ((SpyderPushState) -> Void)?

    init(build: SpyderPushConfiguration?, storage: any SpyderPushStorage,
         send: @escaping Sender = { try await SpyderPushHTTP.post($0, grant: $1, build: $2) }) {
        self.build = build
        self.storage = storage
        self.send = send
        state = build == nil ? .unconfigured : .setup
    }

    private func publish(_ next: SpyderPushState) {
        guard next != state else { return }
        state = next
        changed?(next)
    }
    private func stop() {
        operation = UUID()
        job?.cancel()
        job = nil
        attemptedToken = nil
        confirmedToken = nil
        retryAfter = .distantPast
        failures = 0
    }
    func lock() {
        stop()
        checkedOwner = nil
        publish(build == nil ? .unconfigured : .setup)
    }
    func install(_ data: Data, owner: String) throws {
        guard let build else { throw SpyderPushFailure.invalid }
        let grant = try SpyderPushGrant.read(data, owner: owner, build: build)
        guard try storage.read() == nil else { throw SpyderPushFailure.storage }
        try storage.write(SpyderPushRecord(grant: grant))
        stop()
        checkedOwner = owner
        publish(.disabled)
    }
    func remove(owner: String) throws {
        guard let record = try storage.read(), !record.consent,
              job == nil, (!record.mayBeActive && record.grant.owner == owner) ||
              state == .unrecognized || state == .differentBuild else { throw SpyderPushFailure.invalid }
        try storage.write(nil)
        lock()
    }
    func allow(owner: String) throws {
        guard let build, var record = try storage.read(), record.grant.owner == owner,
              record.grant.matches(build) else { throw SpyderPushFailure.invalid }
        record.consent = true
        try storage.write(record)
        stop()
        checkedOwner = owner
        publish(.waitingToken)
    }
    func consented(owner: String) throws -> Bool {
        guard let build, let record = try storage.read() else { return false }
        return record.consent && record.grant.owner == owner && record.grant.matches(build)
    }
    func sync(owner: String, enabled: Bool, token: Data?, force: Bool = false, now: Date = Date()) async {
        guard let build else { publish(.unconfigured); return }
        if owner != checkedOwner { lock(); checkedOwner = owner }
        do {
            guard var record = try storage.read() else { publish(.setup); return }
            guard record.grant.matches(build) else {
                // Another release may target a different APNs environment or host.
                // Never forward the former credential to the new operator.
                stop()
                if record.consent {
                    record.consent = false
                    try storage.write(record)
                }
                publish(.differentBuild)
                return
            }
            let sameOwner = owner == record.grant.owner
            let subscribing = sameOwner && enabled && record.consent
            if !subscribing && record.consent {
                stop()
                record.consent = false
                try storage.write(record)
            }
            if !subscribing && !record.mayBeActive {
                if !sameOwner { try storage.write(nil) }
                publish(sameOwner ? .disabled : .setup)
                return
            }
            if subscribing && token == nil {
                stop()
                publish(.waitingToken)
                return
            }
            let value = subscribing ? token : nil
            if job != nil && attemptedToken == value { return }
            if !force, attemptedToken == value && now < retryAfter { return }
            if !force, subscribing, let value, value == confirmedToken, case .confirmed(let reply) = state,
               Double(reply.expires_ms) / 1000 > now.timeIntervalSince1970 + 86400 { return }

            job?.cancel()
            let id = UUID()
            operation = id
            confirmedToken = nil
            attemptedToken = value
            let grant = record.grant
            publish(subscribing ? .connecting : .revoking)
            defer { if id == operation { job = nil } }
            for attempt in 0...1 {
                _ = try record.reserve(enabled: subscribing)
                try storage.write(record)
                let request = try SpyderPushRequest(record: record, token: value)
                let send = self.send
                let task = Task { try await send(request, grant, build) }
                job = task
                do {
                    let receipt = try await task.value
                    guard id == operation else { return }
                    guard receipt.sequence == record.sequence, receipt.active == subscribing else {
                        throw SpyderPushFailure.invalid
                    }
                    if !subscribing {
                        record.mayBeActive = false
                        try storage.write(sameOwner ? record : nil)
                    }
                    failures = 0
                    retryAfter = now.addingTimeInterval(60)
                    confirmedToken = value
                    publish(subscribing ? .confirmed(receipt) : sameOwner ? .disabled : .setup)
                    return
                } catch {
                    guard id == operation else { return }
                    if case SpyderPushFailure.stale(let cursor) = error, attempt == 0,
                       cursor >= record.sequence, cursor < Int64.max {
                        record.sequence = cursor
                        continue
                    }
                    failures = min(6, failures + 1)
                    retryAfter = now.addingTimeInterval(min(600, 10 * pow(2, Double(failures))))
                    if error as? SpyderPushFailure == .unknown { publish(.unrecognized) }
                    else if !subscribing { publish(.revokePending) }
                    else if error as? SpyderPushFailure == .denied { publish(.denied) }
                    else if error as? SpyderPushFailure == .rejected { publish(.rejected) }
                    else { publish(.unavailable) }
                    return
                }
            }
        } catch {
            stop()
            publish(.storage)
        }
    }
}

#if canImport(Security)
import Security
@MainActor struct SpyderPushKeychain: SpyderPushStorage {
    private var query: [String: Any] {
        var value: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.spyder.wallet.messenger.subscription.v1",
            kSecAttrAccount as String: "installation",
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS) || targetEnvironment(macCatalyst)
        value[kSecUseDataProtectionKeychain as String] = true
        #endif
        return value
    }
    func read() throws -> SpyderPushRecord? {
        var fields = query
        fields[kSecReturnData as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(fields as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data, data.count <= 4096,
              let record = try? JSONDecoder().decode(SpyderPushRecord.self, from: data) else {
            throw SpyderPushFailure.storage
        }
        return record
    }
    func write(_ record: SpyderPushRecord?) throws {
        guard let record else {
            let result = SecItemDelete(query as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw SpyderPushFailure.storage }
            return
        }
        let data = try JSONEncoder().encode(record)
        let fields = [kSecValueData as String: data]
        let result = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if result == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            #if os(macOS) || targetEnvironment(macCatalyst)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #else
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
            #endif
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw SpyderPushFailure.storage }
        } else if result != errSecSuccess { throw SpyderPushFailure.storage }
    }
}
#endif
