#if SPYDER_MESSENGER_V2 && canImport(Security) && canImport(SpyderCore)
import Foundation
import SpyderCore
import SpyderCommunicationFFI

/// Independent identity-only proof client. No messenger database or wallet funds
/// are required. Every read/prepare uses an authenticated recent snapshot.
@MainActor final class SpyderAccountNetwork {
    enum Failure: Error { case invalid, unavailable, pending, changed }
    struct Device: Decodable, Sendable, Identifiable {
        let key: String; let role: String; let enrolled_at: UInt64; let revoked_at: UInt64?
        var id: String { key }
    }
    struct Status: Decodable, Sendable {
        let kind: String
        let identity_id: String
        let height: UInt64
        let stage: String
        let active_name: String?
        let name_available: Bool?
        let payload: IdentityNetworkOperation?
        let devices: [Device]?
    }
    private struct Query: Encodable, Sendable {
        let kind = "account_setup"
        let identity_id: String; let device_key: String; let controller_key: String?; let name: String?; let revoke_device: String?
    }
    private struct Trusted: Encodable {
        let anchor: SpyderCheckpointAnchor; let validators: SpyderMessengerNetworkConfig.Validators
        let local_checkpoint: SpyderCheckpointRecord?; let now_ms: UInt64; let max_age_ms: UInt64; let max_future_ms: UInt64; let min_height: UInt64; let query: Query?
    }
    private struct Proof: Encodable { let evidence: [String]; let snapshot: String? }
    private struct Reply: Decodable, Sendable { let ok: Bool; let checkpoint: SpyderCheckpointRecord?; let within_freshness_policy: Bool?; let result: Status? }
    private struct Receipt: Decodable { let operation_id: String; let status: String; let fee_spd: UInt64 }
    private let config: SpyderMessengerNetworkConfig
    private let checkpoints: SpyderCheckpointKeychain
    private let sources: [SpyderIdentityProofSource]
    init() throws {
        guard let path = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json") else { throw Failure.unavailable }
        let config = try SpyderMessengerNetworkConfig.decode(Data(contentsOf: path))
        self.config = config; checkpoints = SpyderCheckpointKeychain(anchor: config.anchor)
        sources = try config.proof_origins.map { try SpyderIdentityProofSource(origin: $0) }
    }
    var chainID: String { config.anchor.chain_id }
    var genesis: String { config.anchor.genesis_hash }
    var canSubmit: Bool { config.identity_submit_origin != nil }
    nonisolated private static func verify(_ host: Data, _ proof: Data) throws -> Reply {
        guard host.count <= 128 * 1024, proof.count <= 48 * 1024 * 1024 else { throw Failure.invalid }
        var out = Data(count: 128 * 1024)
        let n = host.withUnsafeBytes { t in proof.withUnsafeBytes { p in out.withUnsafeMutableBytes { b in
            spyder_light_verify_v1(t.bindMemory(to: UInt8.self).baseAddress, t.count, p.bindMemory(to: UInt8.self).baseAddress, p.count, b.bindMemory(to: UInt8.self).baseAddress, b.count)
        } } }
        guard n > 0, n <= out.count else { throw Failure.invalid }; out.count = n
        let r = try JSONDecoder().decode(Reply.self, from: out)
        guard r.ok, r.checkpoint != nil else { throw Failure.invalid }; return r
    }
    private func verify(checkpoint: SpyderCheckpointRecord?, evidence: [String], snapshot: String?, query: Query?, stillCurrent: () -> Bool) async throws -> Reply {
        guard stillCurrent(), !Task.isCancelled else { throw Failure.changed }
        let now = Date().timeIntervalSince1970 * 1000
        guard now.isFinite, now >= 0, now < Double(UInt64.max - 60_000) else { throw Failure.invalid }
        let trusted = Trusted(anchor: config.anchor, validators: config.validators, local_checkpoint: checkpoint, now_ms: UInt64(now), max_age_ms: config.max_age_ms, max_future_ms: config.max_future_ms, min_height: max(config.minimum_height, checkpoint?.height ?? 0), query: query)
        let host = try JSONEncoder().encode(trusted), proof = try JSONEncoder().encode(Proof(evidence: evidence, snapshot: snapshot))
        let reply = try await Task.detached(priority: .userInitiated) { try Self.verify(host, proof) }.value
        guard stillCurrent(), !Task.isCancelled, let next = reply.checkpoint, next.timestamp_ms <= UInt64(now) + config.max_future_ms else { throw Failure.changed }
        if query != nil { guard reply.within_freshness_policy == true, reply.result?.height == next.height else { throw Failure.invalid } }
        try checkpoints.persistVerified(next, floor: max(config.minimum_height, checkpoint?.height ?? 0), requireExisting: checkpoint != nil)
        return reply
    }
    func status(identity: String, device: String, controller: String?, name: String?, revokeDevice: String? = nil, stillCurrent: () -> Bool) async throws -> Status {
        let query = Query(identity_id: identity, device_key: device, controller_key: controller, name: name, revoke_device: revokeDevice)
        var remaining = 512
        for source in sources {
            do {
                guard stillCurrent(), !Task.isCancelled else { throw Failure.changed }
                let snapshot = try await source.snapshot()
                var checkpoint = try checkpoints.restore(floor: config.minimum_height, requireExisting: false)
                var height = checkpoint?.height ?? 0
                guard snapshot.height >= height else { throw Failure.invalid }
                while height < snapshot.height {
                    var evidence: [String] = []; var bytes = 0; var target = height
                    while target < snapshot.height, remaining > 0, evidence.count < 128 {
                        guard stillCurrent(), !Task.isCancelled else { throw Failure.changed }
                        let item = try await source.evidence(target + 1)
                        remaining -= 1
                        if bytes + item.utf8.count > 8 * 1024 * 1024 { break }
                        evidence.append(item); bytes += item.utf8.count; target += 1
                    }
                    guard !evidence.isEmpty else { throw Failure.pending }
                    let reply = try await verify(checkpoint: checkpoint, evidence: evidence, snapshot: nil, query: nil, stillCurrent: stillCurrent)
                    guard reply.checkpoint?.height == target else { throw Failure.invalid }
                    checkpoint = reply.checkpoint; height = target
                }
                let reply = try await verify(checkpoint: checkpoint, evidence: [], snapshot: snapshot.snapshot, query: query, stillCurrent: stillCurrent)
                guard let result = reply.result, result.kind == "account_setup", result.identity_id == identity, result.height == snapshot.height else { throw Failure.invalid }
                return result
            } catch {
                guard stillCurrent(), !Task.isCancelled else { throw Failure.changed }
                if remaining == 0 { throw Failure.pending }
            }
        }
        throw Failure.unavailable
    }
    /// Native service login uses the same independently verified registry as
    /// Messenger. A server session never supplies this proof or chain anchor.
    func universalRegistryAccess(request: UniversalDeviceLoginRequest,
                                 stillCurrent: () -> Bool) async throws -> UniversalRegistryAccess {
        try request.validate()
        guard request.account.chain_id == chainID, request.account.genesis_hash == genesis,
              stillCurrent(), !Task.isCancelled else { throw UniversalIdentityError.contextChanged }
        let state = try await status(identity: request.account.identity_id, device: request.device_key,
                                     controller: nil, name: nil, stillCurrent: stillCurrent)
        guard stillCurrent(), !Task.isCancelled, state.stage == "device_active",
              state.devices?.contains(where: { $0.key == request.device_key && $0.role == "wallet" && $0.revoked_at == nil }) == true else {
            throw UniversalIdentityError.deviceNotAuthorized
        }
        return try UniversalRegistryAccess(account: request.account, deviceKey: request.device_key,
                                          height: state.height, activeName: state.active_name)
    }

    /// 202 means queued locally, never finalized. The caller must synchronize
    /// again before reporting success. No fallback POST or automatic retransmit.
    func submit(_ signed: Data, stillCurrent: () -> Bool) async throws {
        guard stillCurrent(), !Task.isCancelled, let origin = config.identity_submit_origin else { throw Failure.unavailable }
        let response = try await SpyderBoundedProofHTTP.submit(origin.appendingPathComponent("v1/identity/operations"), body: signed)
        guard stillCurrent(), !Task.isCancelled else { throw Failure.changed }
        let receipt = try JSONDecoder().decode(Receipt.self, from: response)
        _ = try IdentityNetworkOperation.key(receipt.operation_id)
        guard receipt.status == "queued_locally_not_finalized", receipt.fee_spd == 0 else { throw Failure.invalid }
    }
}
#endif
