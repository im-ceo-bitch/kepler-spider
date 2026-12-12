#if canImport(Security) && canImport(SpyderCore)
import Foundation
import SpyderCore

/// Candidate-only bootstrap. Caller provides pinned native config and a durable
/// checkpoint callback, obtained independently of the directory. It must also
/// own the Wallet unlock epoch. Never automatically enroll a missing identity.
@MainActor enum SpyderWalletIdentityBootstrap {
    /// Entry point for a deliberately provisioned candidate build. No automatic
    /// trust anchor discovery or legacy fallback. The caller supplies the current
    /// Wallet epoch and independently pinned config; no config is bundled here.
    static func startAndRegister(config: Data, chain: String, genesis: String, identity: String, device: String,
                                 name: String?, databaseExists: Bool, allowCreate: Bool,
                                 sources: [SpyderIdentityProofSource],
                                 persistCheckpoint: @escaping @Sendable (Data) throws -> Void,
                                 stillUnlocked: @escaping @MainActor () -> Bool,
                                 listenAddresses: [String] = [], directory: @escaping SpyderNativeWalletBackend.PeerDirectory) async throws -> any SpyderMessengerCandidateBackend {
        try await SpyderMessengerCandidateRegistry.provision(expectedIdentity: identity, stillUnlocked: stillUnlocked) {
            try await start(config: config, chain: chain, genesis: genesis, identity: identity, device: device,
                            name: name, databaseExists: databaseExists, allowCreate: allowCreate,
                            sources: sources, persistCheckpoint: persistCheckpoint, stillUnlocked: stillUnlocked,
                            listenAddresses: listenAddresses, directory: directory)
        }
    }
    static func start(config: Data, chain: String, genesis: String, identity: String, device: String,
                      name: String?, databaseExists: Bool, allowCreate: Bool,
                      sources: [SpyderIdentityProofSource],
                      persistCheckpoint: @escaping @Sendable (Data) throws -> Void,
                      stillUnlocked: @escaping @MainActor () -> Bool,
                      listenAddresses: [String] = [], directory: @escaping SpyderNativeWalletBackend.PeerDirectory) async throws -> SpyderNativeWalletBackend {
        guard SpyderMessengerCutoverPolicy.nativeLinked, stillUnlocked(), !Task.isCancelled else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        let keychain = try SpyderMessengerKeychain(chain:chain,genesis:genesis,identity:identity,device:device)
        let material = try await keychain.open(allowCreate:allowCreate,databaseExists:databaseExists)
        guard stillUnlocked() else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        let now = Date().timeIntervalSince1970 * 1000
        guard now.isFinite, now >= 0, now < Double(UInt64.max - 86_400_000) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let issued = UInt64(now)
        let binding = CommunicationDeviceBinding(chainID:chain,genesisHash:genesis,identityID:identity,deviceKey:device,
            transportPublicKey:material.transport_public_key,signalIdentity:material.signal_identity,issuedMS:issued,expiresMS:issued+86_400_000)
        let signed = try await PersonalIdentityStore.signCommunicationBinding(binding,expectedChainID:chain,expectedGenesis:genesis,expectedIdentity:identity)
        guard stillUnlocked(), !Task.isCancelled else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        let host = try await SpyderNativeHost.open(config:config,storageKey:SpyderMessengerKeyMaterial.bytes(material.storage_key,max:32),
            transportKey:SpyderMessengerKeyMaterial.bytes(material.transport_key,max:512),persistCheckpoint:persistCheckpoint)
        do {
            let backend = try await SpyderNativeWalletBackend.openSynchronized(channel:host.walletChannel(),name:name,identity:identity,
                sources:sources,signedLocal:JSONEncoder().encode(signed),signalKey:material.signal_key,
                peerStore:SpyderKnownPeerKeychain.store(chain:chain,genesis:genesis,identity:identity,device:device),directory:directory)
            guard listenAddresses.count <= 8, listenAddresses.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            for address in listenAddresses {
                let reply = try await host.command(JSONSerialization.data(withJSONObject: ["op":"listen", "address":address]))
                guard let obj = try JSONSerialization.jsonObject(with: reply) as? [String: Any], obj["ok"] as? Bool == true, obj["value"] is NSNull else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
            }
            guard stillUnlocked(), !Task.isCancelled else { backend.lock(); throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
            return backend
        } catch { await host.close(); throw error }
    }
}
#endif
