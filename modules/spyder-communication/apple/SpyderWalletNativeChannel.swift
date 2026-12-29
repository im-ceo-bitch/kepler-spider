import Foundation

/// Proof sync may suspend on a directory read while the Wallet locks or the
/// user changes. Recheck the original startup attempt around native commands.
/// Its predicate becomes invalid after startup and can retain the entire app.
@MainActor final class SpyderWalletStartupAuthorization {
    private var current: (@MainActor () -> Bool)?

    init(stillUnlocked: @escaping @MainActor () -> Bool) {
        current = stillUnlocked
    }

    func check() throws {
        try Task.checkCancellation()
        // Cancellation also stops proof sync from trying the next mirror.
        if let current, !current() { throw CancellationError() }
    }

    func finish() throws {
        try check()
        // The registry and the backend now own the normal session lifecycle.
        current = nil
    }
}

// Compile this file in the candidate Wallet target together with SpyderNativeHost
// and the linked Rust static library. No test double may be linked there.
extension SpyderNativeHost {
    func walletChannel(startup: SpyderWalletStartupAuthorization) -> SpyderNativeCommandChannel {
        SpyderNativeCommandChannel(command: { [self] data in
            try await startup.check()
            let result = try await command(data, forwardPeerRejection: true)
            try await startup.check()
            return result
        }, close: { [self] in await close() },
           changes: { [self] in revisions() })
    }
}
