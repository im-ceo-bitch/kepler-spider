import Foundation
@main struct Driver {
    static func main() {
        for replacing in [false, true] {
            for exists in [false, true] {
                for unchanged in [false, true] {
                    for known in [false, true] {
                        let result = SpyderVaultEditPolicy.permits(replacing: replacing, exists: exists, unchanged: unchanged, knownLocally: known)
                        precondition(result == (replacing ? (exists && unchanged) : (!exists && !known)))
                    }
                }
            }
        }
        precondition(SpyderVaultSearch.accountTerm("  Найди мой пароль от Google  ") == "Google")
        precondition(SpyderVaultSearch.accountTerm("find password for GitHub") == "GitHub")
        precondition(SpyderVaultSearch.accountTerm("Apple") == "Apple")
        precondition(SpyderVaultSearch.matches("  GOOGLE ", fields: ["Google", "example.test"]))
        precondition(!SpyderVaultSearch.matches("secret", fields: ["Google", "example.test"]))
        precondition(SpyderVaultSearch.matches("  ", fields: ["Google"]))
        print("PASS Vault 2.0: 16 edit combinations and 6 search checks")
    }
}
