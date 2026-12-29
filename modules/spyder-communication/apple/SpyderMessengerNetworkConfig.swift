import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Independently reviewed configuration bundled by the build
/// operator. Never load an anchor from a remote directory or a writable file.
struct SpyderMessengerNetworkConfig: Codable, Sendable {
    // Generated only in a private staging tree after network approval.
    // Neither the bundled JSON itself nor an environment variable may select
    // a production trust root. The pilot still accepts only its own chain.
    private struct PublicProfile: Sendable {
        let chain: String
        let genesis: String
        let validators: String
        let resource: String
    }
    private static let publicProfile: PublicProfile? = nil

    private var expectedNetwork: Bool {
        guard let pin = Self.publicProfile else { return anchor.chain_id == "spider-names-devnet-1" }
        return anchor.chain_id == pin.chain && anchor.genesis_hash == pin.genesis &&
            anchor.validator_set_hash == pin.validators
    }

    struct Validator: Codable, Sendable { let public_key: String; let power: UInt64 }
    struct Validators: Codable, Sendable { let chain_id: String; let genesis_hash: String; let members: [Validator] }
    let version: Int
    let anchor: SpyderCheckpointAnchor
    let validators: Validators
    let proof_origins: [URL]
    let directory_origins: [URL]
    var identity_submit_origin: URL? = nil
    let listen_addresses: [String]
    var relay_addresses: [String]? = nil
    // An explicit opt-in exists only for the single-node names devnet.
    var pilot_topology: String? = nil
    var pilotPublicationOrigin: URL? {
        guard pilot_topology == "single-vps-v1", Self.publicProfile == nil,
              (try? validate()) != nil else { return nil }
        return directory_origins.first
    }
    let max_age_ms: UInt64
    let max_future_ms: UInt64
    let minimum_height: UInt64
    enum Failure: Error { case invalid, missing, missingCheckpoint }
    private static func hash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func origins(_ values: [URL], minimum: Int) -> Bool {
        var hosts = Set<String>()
        return (minimum...8).contains(values.count) && values.allSatisfy { value in
            guard let c = URLComponents(url: value, resolvingAgainstBaseURL: false),
                  c.scheme == "https", let host = c.host, !host.isEmpty,
                  c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
                  c.path.isEmpty || c.path == "/" else { return false }
            let canonical = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            // Prevent accidentally pointing the new identity/directory client
            // at the retired Worker or another workers.dev endpoint. Custom
            // domain hosting still requires independent operator review.
            guard canonical != "workers.dev", !canonical.hasSuffix(".workers.dev") else { return false }
            return hosts.insert(canonical).inserted
        }
    }
    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= 128 * 1024 else { throw Failure.invalid }
        #if canImport(CryptoKit)
        if let pin = publicProfile {
            // Bind endpoints, mailbox authority and push environment as well as consensus.
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard hash == pin.resource else { throw Failure.invalid }
        }
        #elseif !os(Linux)
        // Linux preflight verifies the entire file on the build host.
        guard publicProfile == nil else { throw Failure.invalid }
        #endif
        let config = try JSONDecoder().decode(Self.self, from: data)
        try config.validate(); return config
    }
    func validate() throws {
        let minimum = pilot_topology == nil ? 2 : 1
        if let pilot_topology {
            guard pilot_topology == "single-vps-v1", Self.publicProfile == nil,
                  anchor.chain_id == "spider-names-devnet-1", validators.members.count == 1,
                  proof_origins.count == 1, proof_origins == directory_origins,
                  identity_submit_origin == proof_origins.first, relay_addresses?.count == 1,
                  max_age_ms == 300_000, max_future_ms <= 30_000, minimum_height == 0
            else { throw Failure.invalid }
        }
        guard version == 1, expectedNetwork,
              Self.hash(anchor.genesis_hash), Self.hash(anchor.validator_set_hash),
              validators.chain_id == anchor.chain_id, validators.genesis_hash == anchor.genesis_hash,
              (1...128).contains(validators.members.count),
              Set(validators.members.map(\.public_key)).count == validators.members.count,
              validators.members.allSatisfy({ Self.hash($0.public_key) && $0.power > 0 }),
              Self.origins(proof_origins, minimum: minimum), Self.origins(directory_origins, minimum: minimum),
              identity_submit_origin.map({ proof_origins.contains($0) }) ?? true,
              (1...8).contains(listen_addresses.count), Set(listen_addresses).count == listen_addresses.count,
              listen_addresses.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= 512 && $0.utf8.allSatisfy { (33...126).contains($0) } }),
              (1...86_400_000).contains(max_age_ms), max_future_ms <= 60_000 else { throw Failure.invalid }
        let relays = relay_addresses ?? []
        guard relays.count <= 4, Set(relays).count == relays.count,
              relays.allSatisfy(Self.relayAddress) else { throw Failure.invalid }
        // The exact validator-set hash and signatures are verified independently in Rust.
    }
    private static func relayAddress(_ value: String) -> Bool {
        guard value.hasPrefix("/"), value.utf8.count <= 512,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
        let p = value.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard p.count == 6 || p.count == 7,
              ["ip4", "ip6", "dns", "dns4", "dns6"].contains(p[0]), !p[1].isEmpty,
              let port = UInt16(p[3]), port > 0 else { return false }
        let host = p[1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard host != "workers.dev", !host.hasSuffix(".workers.dev") else { return false }
        let i = p.count - 2
        guard (p.count == 6 && p[2] == "tcp") || (p.count == 7 && p[2] == "udp" && p[4] == "quic-v1"),
              p[i] == "p2p", (32...128).contains(p[i+1].utf8.count),
              p[i+1].utf8.allSatisfy({ "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz".utf8.contains($0) }) else { return false }
        return true // Rust parses the exact Multiaddr and cryptographic PeerId.
    }
    /// Fresh-device acceptance requires a public submission endpoint and an
    /// initial checkpoint obtainable by this revision. A read-only proof
    /// configuration can still be used for compile-only experiments.
    func validateFreshEnrollment() throws {
        try validate()
        guard identity_submit_origin != nil, minimum_height == 0 else { throw Failure.missingCheckpoint }
    }
    private struct HostConfig: Encodable {
        let anchor: SpyderCheckpointAnchor; let validators: Validators
        let checkpoint: SpyderCheckpointRecord?; let database: String
        let max_age_ms: UInt64; let max_future_ms: UInt64; let min_height: UInt64; let relay_addresses: [String]
    }
    func hostConfig(database: URL, checkpoint: SpyderCheckpointRecord?, databaseExists: Bool) throws -> Data {
        try validate()
        guard database.isFileURL, database.path.hasPrefix("/"), database.lastPathComponent == "messages.sqlite" else { throw Failure.invalid }
        if let checkpoint { try SpyderCheckpointPolicy.validate(checkpoint, anchor: anchor, floor: minimum_height) }
        else if databaseExists || minimum_height > 0 { throw Failure.missingCheckpoint }
        let config = HostConfig(anchor: anchor, validators: validators, checkpoint: checkpoint, database: database.path,
            max_age_ms: max_age_ms, max_future_ms: max_future_ms, min_height: max(minimum_height, checkpoint?.height ?? 0), relay_addresses: relay_addresses ?? [])
        return try JSONEncoder().encode(config)
    }
}
