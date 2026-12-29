#if SPYDER_MESSENGER_V2 && canImport(Security) && canImport(SpyderCore)
import Foundation
import SpyderCore

/// Candidate startup only. Existing Wallet authorization is checked both before
/// and after every suspension. No automatic identity enrollment, no financial key,
/// no remote-selected trust anchor, and no fallback to legacy chat.
@MainActor enum SpyderMessengerStartup {
    static func activate(wallet: WalletAccess, ticket: SpyderIdentitySessionTicket, active: @escaping @MainActor () -> Bool) async throws {
        let stillUnlocked: @MainActor () -> Bool = {
            wallet.isCurrentIdentity(ticket, active: active()) && !Task.isCancelled
        }
        guard SpyderMessengerCutoverPolicy.nativeLinked, stillUnlocked(), SpyderMessengerCandidateRegistry.provider == nil,
              let binding = try SpyderPersonalBinding.read(), binding.accountID == ticket.rootAccountID, binding.identityID == ticket.identityID,
              let file = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json") else {
            throw SpyderMessengerCutoverPolicy.Failure.unavailable
        }
        let config = try SpyderMessengerNetworkConfig.decode(Data(contentsOf: file))
        guard !(config.relay_addresses ?? []).isEmpty else { throw SpyderMessengerNetworkConfig.Failure.invalid }
        guard stillUnlocked(), let certificate = try PersonalIdentityStore.unlock(role: .wallet),
              certificate.verify(), certificate.role == .wallet, certificate.identityID == binding.identityID else {
            throw SpyderMessengerCutoverPolicy.Failure.contextChanged
        }
        let device = IdentityConsensusPairing.deviceKey(certificate)
        let fm = FileManager.default
        var directory = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpyderMessenger-v2", isDirectory: true)
            .appendingPathComponent(config.anchor.chain_id, isDirectory: true)
            .appendingPathComponent(config.anchor.genesis_hash, isDirectory: true)
            .appendingPathComponent(binding.identityID, isDirectory: true)
            .appendingPathComponent(device, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues(); resourceValues.isExcludedFromBackup = true
        try directory.setResourceValues(resourceValues)
        let database = directory.appendingPathComponent("messages.sqlite")
        // Sidecars also count as existing state. Never generate a replacement key
        // or clear trusted state on an interrupted or corrupt database.
        let databaseExists = [database.path, database.path + "-wal", database.path + "-shm", database.path + "-journal"].contains { fm.fileExists(atPath: $0) }
        let checkpoints = SpyderCheckpointKeychain(anchor: config.anchor)
        let saved = try checkpoints.restore(floor: config.minimum_height, requireExisting: databaseExists)
        let nativeConfig = try config.hostConfig(database: database, checkpoint: saved, databaseExists: databaseExists)
        let sources = try config.proof_origins.map { try SpyderIdentityProofSource(origin: $0) }
        let peers = try SpyderPeerDirectory(origins: config.directory_origins)
        let floor = max(config.minimum_height, saved?.height ?? 0)
        guard stillUnlocked() else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        _ = try await SpyderWalletIdentityBootstrap.startAndRegister(config: nativeConfig,
            chain: config.anchor.chain_id, genesis: config.anchor.genesis_hash, identity: binding.identityID, device: device,
            name: nil, databaseExists: databaseExists, allowCreate: !databaseExists, sources: sources,
            persistCheckpoint: { data in
                guard data.count <= 16 * 1024 else { throw SpyderMessengerNetworkConfig.Failure.invalid }
                let next = try JSONDecoder().decode(SpyderCheckpointRecord.self, from: data)
                try checkpoints.persistVerified(next, floor: floor, requireExisting: saved != nil)
            }, stillUnlocked: stillUnlocked, listenAddresses: config.listen_addresses,
            publicationOrigin: config.pilotPublicationOrigin,
            directory: { name, identity in try await peers.lookup(name: name, identity: identity) })
    }
}
#endif
