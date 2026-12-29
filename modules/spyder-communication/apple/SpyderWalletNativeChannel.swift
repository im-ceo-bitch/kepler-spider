import Foundation

// Compile this file in the candidate Wallet target together with SpyderNativeHost
// and the linked Rust static library. No test double may be linked there.
extension SpyderNativeHost {
    func walletChannel() -> SpyderNativeCommandChannel {
        SpyderNativeCommandChannel(command: { [self] data in try await command(data, forwardPeerRejection: true) },
                                   close: { [self] in await close() },
                                   changes: { [self] in revisions() })
    }
}
