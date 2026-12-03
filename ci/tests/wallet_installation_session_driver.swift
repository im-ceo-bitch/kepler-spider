import Foundation
@main struct SessionDriver {
    static func main() {
        let available: Set<String> = ["primary", "old", "new"]
        func resolved(_ session: Bool?, _ ids: [String], _ selected: String?) -> [String] {
            WalletSessionPolicy.authorizedIDs(session: session, savedIDs: ids, selectedID: selected, availableIDs: available)
        }
        precondition(resolved(nil, [], nil).isEmpty)
        precondition(resolved(false, [], nil).isEmpty)
        precondition(resolved(false, ["primary"], "primary").isEmpty)
        precondition(resolved(nil, ["primary", "old"], "old") == ["primary", "old"])
        precondition(resolved(nil, ["primary"], nil).isEmpty)
        precondition(resolved(true, ["new"], "new") == ["new"])
        precondition(resolved(true, ["old"], "old") == ["old"])
        precondition(resolved(true, ["missing"], "missing").isEmpty)
        precondition(resolved(true, ["old", "old"], "old") == ["old"])
        print("PASS: 9 installation-session scenarios")
    }
}
