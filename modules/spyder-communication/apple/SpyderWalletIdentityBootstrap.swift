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
                                 listenAddresses: [String] = [], publicationOrigin: URL? = nil, directory: @escaping SpyderNativeWalletBackend.PeerDirectory) async throws -> any SpyderMessengerCandidateBackend {
        try await SpyderMessengerCandidateRegistry.provision(expectedIdentity: identity, stillUnlocked: stillUnlocked) {
            try await start(config: config, chain: chain, genesis: genesis, identity: identity, device: device,
                            name: name, databaseExists: databaseExists, allowCreate: allowCreate,
                            sources: sources, persistCheckpoint: persistCheckpoint, stillUnlocked: stillUnlocked,
                            listenAddresses: listenAddresses, publicationOrigin: publicationOrigin, directory: directory)
        }
    }
    static func start(config: Data, chain: String, genesis: String, identity: String, device: String,
                      name: String?, databaseExists: Bool, allowCreate: Bool,
                      sources: [SpyderIdentityProofSource],
                      persistCheckpoint: @escaping @Sendable (Data) throws -> Void,
                      stillUnlocked: @escaping @MainActor () -> Bool,
                      listenAddresses: [String] = [], publicationOrigin: URL? = nil, directory: @escaping SpyderNativeWalletBackend.PeerDirectory) async throws -> SpyderNativeWalletBackend {
        guard SpyderMessengerCutoverPolicy.nativeLinked, stillUnlocked(), !Task.isCancelled else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
        guard listenAddresses.count <= 8, listenAddresses.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }) else {
            throw SpyderMessengerCutoverPolicy.Failure.unavailable
        }
        let startup = SpyderWalletStartupAuthorization(stillUnlocked: stillUnlocked)
        let keychain = try SpyderMessengerKeychain(chain:chain,genesis:genesis,identity:identity,device:device)
        let material = try await keychain.open(allowCreate:allowCreate,databaseExists:databaseExists)
        try startup.check()
        let now = Date().timeIntervalSince1970 * 1000
        guard now.isFinite, now >= 0, now < Double(UInt64.max - 86_400_000) else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
        let issued = UInt64(now)
        let binding = CommunicationDeviceBinding(chainID:chain,genesisHash:genesis,identityID:identity,deviceKey:device,
            transportPublicKey:material.transport_public_key,signalIdentity:material.signal_identity,issuedMS:issued,expiresMS:issued+86_400_000)
        let signed = try await PersonalIdentityStore.signCommunicationBinding(binding,expectedChainID:chain,expectedGenesis:genesis,expectedIdentity:identity)
        try startup.check()
        let host = try await openHost(config: config, material: material, persistCheckpoint: persistCheckpoint)
        var candidate: SpyderNativeWalletBackend?
        do {
            try startup.check()
            let channel = host.walletChannel(startup: startup)
            let signedLocal = try JSONEncoder().encode(signed)
            let backend = try await SpyderNativeWalletBackend.openSynchronized(channel:channel,name:name,identity:identity,
                sources:sources,signedLocal:signedLocal,signalKey:material.signal_key,
                peerStore:SpyderKnownPeerKeychain.store(chain:chain,genesis:genesis,identity:identity,device:device),directory:directory)
            candidate = backend
            try startup.check()
            for address in listenAddresses {
                let request = try JSONSerialization.data(withJSONObject: ["op":"listen", "address":address])
                let reply = try await channel.command(request)
                guard let obj = try JSONSerialization.jsonObject(with: reply) as? [String: Any],
                      obj["ok"] as? Bool == true, obj["value"] is NSNull else {
                    throw SpyderMessengerCutoverPolicy.Failure.unavailable
                }
            }
            try startup.finish()
            if let publicationOrigin {
                try backend.maintainPilot(sources: sources, signed: signedLocal)
                backend.publishPilotBinding(signedLocal, origin: publicationOrigin)
            }
            return backend
        } catch {
            candidate?.lock()
            await host.close()
            throw error
        }
    }

    /// Keep the decoded key buffers local to host creation. Swift strings and
    /// framework-owned copies have separate lifetimes.
    private static func openHost(config: Data, material: SpyderMessengerKeyMaterial,
                                 persistCheckpoint: @escaping @Sendable (Data) throws -> Void) async throws -> SpyderNativeHost {
        var storage = try SpyderMessengerKeyMaterial.bytes(material.storage_key, max: 32)
        defer { storage.resetBytes(in: 0..<storage.count) }
        var transport = try SpyderMessengerKeyMaterial.bytes(material.transport_key, max: 512)
        defer { transport.resetBytes(in: 0..<transport.count) }
        return try await SpyderNativeHost.open(config: config, storageKey: storage,
                                               transportKey: transport, persistCheckpoint: persistCheckpoint)
    }
}
#endif
