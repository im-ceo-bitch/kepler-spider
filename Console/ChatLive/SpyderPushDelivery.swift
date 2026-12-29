import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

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
    // A short unlock may reuse a previously acknowledged lease only after a
    // fresh callback from APNs and a fresh grant/consent check. Nothing in
    // this memo can authorize a request. No APNs token is stored on disk.
    private struct Confirmation {
        let received: Date
        let renew: Date
        let receipt: SpyderPushReceipt
        let marker: Data?
    }
    typealias Marker = @Sendable (SpyderPushGrant, Data) -> Data?
    private let marker: Marker
    private var confirmation: Confirmation?
    private nonisolated static func makeMarker(_ grant: SpyderPushGrant, _ token: Data) -> Data? {
        #if canImport(CryptoKit)
        // Fixed-length grant fields, no concatenation ambiguity.
        var hash = SHA256()
        hash.update(data: Data(grant.owner.utf8))
        hash.update(data: Data(grant.secret.utf8))
        hash.update(data: token)
        return Data(hash.finalize())
        #else
        // No cross-lock reuse without an available system digest provider.
        return nil
        #endif
    }
    private var checkedOwner: String?
    private var retryAfter = Date.distantPast
    private var failures = 0
    private(set) var state: SpyderPushState
    var changed: ((SpyderPushState) -> Void)?

    convenience init(build: SpyderPushConfiguration?, storage: any SpyderPushStorage,
                     send: @escaping Sender = { try await SpyderPushHTTP.post($0, grant: $1, build: $2) }) {
        self.init(build: build, storage: storage, marker: { SpyderPushDelivery.makeMarker($0, $1) }, send: send)
    }
    init(build: SpyderPushConfiguration?, storage: any SpyderPushStorage,
         marker: @escaping Marker, send: @escaping Sender) {
        self.build = build
        self.storage = storage
        self.marker = marker
        self.send = send
        state = build == nil ? .unconfigured : .setup
    }

    private func publish(_ next: SpyderPushState) {
        guard next != state else { return }
        state = next
        changed?(next)
    }
    /// Next useful foreground check. Changes in authorization, token and user
    /// settings are event-driven and always take precedence over this timer.
    func nextSyncInterval(now: Date = Date()) -> TimeInterval? {
        switch state {
        case .unconfigured, .setup, .disabled, .waitingToken, .differentBuild: return nil
        case .connecting, .revoking: return 20
        case .storage: return 30
        case .confirmed:
            guard let confirmation, now >= confirmation.received else { return 1 }
            return max(1, min(21_600, confirmation.renew.timeIntervalSince(now)))
        case .revokePending, .unavailable, .unrecognized, .denied, .rejected:
            return max(1, min(600, retryAfter.timeIntervalSince(now)))
        }
    }
    private func stop(keepConfirmation: Bool = false) {
        operation = UUID()
        job?.cancel()
        job = nil
        attemptedToken = nil
        if !keepConfirmation { confirmation = nil }
        retryAfter = .distantPast
        failures = 0
    }
    func lock() {
        stop(keepConfirmation: true)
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
        guard checkedOwner == owner, let record = try storage.read(), !record.consent,
              job == nil, (!record.mayBeActive && record.grant.owner == owner) ||
              state == .unrecognized || state == .differentBuild else { throw SpyderPushFailure.invalid }
        try storage.write(nil)
        confirmation = nil
        lock()
    }
    func allow(owner: String) throws {
        guard let build, var record = try checkedRecord(), record.grant.owner == owner,
              record.grant.matches(build) else { throw SpyderPushFailure.invalid }
        record.consent = true
        try storage.write(record)
        stop()
        checkedOwner = owner
        publish(.waitingToken)
    }
    private func checkedRecord() throws -> SpyderPushRecord? {
        guard let record = try storage.read() else { return nil }
        let grant = record.grant
        guard grant.matches(.init(push_origin: grant.origin, push_environment: grant.environment)),
              record.sequence >= 0, !record.mayBeActive || record.sequence > 0 else {
            throw SpyderPushFailure.storage
        }
        return record
    }
    func consented(owner: String) throws -> Bool {
        guard let build, let record = try checkedRecord() else { return false }
        return record.consent && record.grant.owner == owner && record.grant.matches(build)
    }
    func sync(owner: String, enabled: Bool, token: Data?, force: Bool = false, now: Date = Date()) async {
        guard let build else { publish(.unconfigured); return }
        // An obsolete foreground check cannot initiate registration. An
        // explicit opt-out must still durably record the user's decision.
        guard !enabled || !Task.isCancelled else { return }
        if owner != checkedOwner { lock(); checkedOwner = owner }
        do {
            guard var record = try checkedRecord() else { stop(); publish(.setup); return }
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
                stop()
                if !sameOwner { try storage.write(nil) }
                publish(sameOwner ? .disabled : .setup)
                return
            }
            if subscribing && token == nil {
                stop(keepConfirmation: true)
                publish(.waitingToken)
                return
            }
            let value = subscribing ? token : nil
            if let value, !SpyderPushRequest.validToken(value) {
                stop()
                publish(.waitingToken)
                return
            }
            if job != nil && attemptedToken == value { return }
            if !force, let value, let confirmed = confirmation,
               record.mayBeActive, record.sequence == confirmed.receipt.sequence,
               now >= confirmed.received, now < confirmed.renew {
                let recent = now.timeIntervalSince(confirmed.received) < 300
                let matches = confirmed.marker.map { marker(record.grant, value) == $0 }
                if (matches ?? true) && (attemptedToken == value || (recent && matches == true)) {
                    attemptedToken = value
                    publish(.confirmed(confirmed.receipt))
                    return
                }
            }
            if !force, attemptedToken == value, retryAfter > now,
               retryAfter.timeIntervalSince(now) <= 600 { return }

            job?.cancel()
            if attemptedToken != value { failures = 0 }
            retryAfter = .distantPast
            confirmation = nil
            let id = UUID()
            operation = id
            attemptedToken = value
            let grant = record.grant
            publish(subscribing ? .connecting : .revoking)
            guard id == operation else { return }
            defer { if id == operation { job = nil } }
            for attempt in 0...1 {
                _ = try record.reserve(enabled: subscribing)
                try storage.write(record)
                let request = try SpyderPushRequest(record: record, token: value)
                let send = self.send
                let task = Task {
                    try Task.checkCancellation()
                    return try await send(request, grant, build)
                }
                job = task
                let response = await task.result
                guard id == operation else { return }
                // A missing/replaced record or a failed read cannot confer
                // consent or allow an old operation to overwrite a new grant.
                guard try checkedRecord() == record else { throw SpyderPushFailure.storage }
                do {
                    let receipt = try response.get()
                    let timestamp = now.timeIntervalSince1970 * 1000
                    guard timestamp >= 1, timestamp < Double(Int64.max) else { throw SpyderPushFailure.invalid }
                    try receipt.validate(request: request, now: Int64(timestamp))
                    if subscribing, let value {
                        let lifetime = Double(receipt.expires_ms) / 1000 - now.timeIntervalSince1970
                        let delay = min(21_600, lifetime, max(60, lifetime / 2))
                        confirmation = Confirmation(received: now, renew: now.addingTimeInterval(delay),
                                                    receipt: receipt, marker: marker(grant, value))
                    } else {
                        record.mayBeActive = false
                        do { try storage.write(sameOwner ? record : nil) }
                        catch { throw SpyderPushFailure.storage }
                    }
                    failures = 0
                    publish(subscribing ? .confirmed(receipt) : sameOwner ? .disabled : .setup)
                    return
                } catch {
                    if error as? SpyderPushFailure == .storage { throw error }
                    if case SpyderPushFailure.stale(let cursor) = error,
                       cursor >= record.sequence, cursor < Int64.max {
                        record.sequence = cursor
                        if attempt == 0 { continue }
                        // Keep the newest cursor after a second conflict. A
                        // later retry must not replay the obsolete sequence.
                        try storage.write(record)
                    }
                    failures = min(6, failures + 1)
                    let permanent = [SpyderPushFailure.unknown, .denied, .rejected].contains { $0 == error as? SpyderPushFailure }
                    retryAfter = now.addingTimeInterval(permanent ? 600 : min(600, 10 * pow(2, Double(failures))))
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
    private var protection: CFString {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #else
        return kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        #endif
    }
    func read() throws -> SpyderPushRecord? {
        var fields = query
        fields[kSecReturnData as String] = true
        fields[kSecReturnAttributes as String] = true
        fields[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(fields as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let item = value as? [String: Any],
              item[kSecAttrAccessible as String] as? String == protection as String,
              let data = item[kSecValueData as String] as? Data, data.count <= 4096,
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
            add[kSecAttrAccessible as String] = protection
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw SpyderPushFailure.storage }
        } else if result != errSecSuccess { throw SpyderPushFailure.storage }
    }
}
#endif
