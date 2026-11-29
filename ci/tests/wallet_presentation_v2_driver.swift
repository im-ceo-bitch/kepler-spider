import Foundation

@main struct Driver {
    static func main() {
        var checks = 0
        // Exhaustively exercise mismatched/absent account IDs and all three gates.
        for request in [nil, "a", "b", ""] as [String?] {
            for active in ["a", "b", ""] {
                for verifiedID in [nil, "a", "b", ""] as [String?] {
                    for verified in [false, true] {
                        for unlocked in [false, true] {
                            for visible in [false, true] {
                                let expected = !active.isEmpty && request == active && verifiedID == active && verified && unlocked && visible
                                precondition(WalletNetworkPresentation.canOpen(requestedWalletID: request, activeWalletID: active, verifiedWalletID: verifiedID, verified: verified, unlocked: unlocked, visible: visible) == expected)
                                checks += 1
                            }
                        }
                    }
                }
            }
        }
        print("PASS wallet presentation 2.0: \(checks) cases")
    }
}
