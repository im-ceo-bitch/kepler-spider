import Foundation

@main struct ImmediateDeletionChecks {
    static func main() throws {
        let origin = "https://case.spyder.ac"
        let site = "https://messenger.spyder.ac"
        let pages = ["SpyderPrivacyURL": "privacy", "SpyderSupportURL": "support", "SpyderTermsURL": "terms"]
        var fields: [String:Any] = ["SpyderDeletionDays": 0, "SpyderCaseOrigin": origin]
        for (key, page) in pages { fields[key] = site + "/ru/" + page }
        guard let active = SpyderOperator.parse(fields) else { fatalError("Missing public profile") }
        precondition(active.days == 0)
        precondition(SpyderOperator.resolve("SpyderCaseOrigin", language: "en", profile: nil) == nil)
        precondition(SpyderOperator.resolve("SpyderCaseOrigin", language: "en", profile: active)?.absoluteString == origin)
        for language in ["ru", "uz", "en"] {
            for (key, page) in pages {
                let expected = site + "/" + language + "/" + page
                precondition(SpyderOperator.resolve(key, language: language, profile: nil)?.absoluteString == expected)
                precondition(SpyderOperator.resolve(key, language: language, profile: active)?.absoluteString == expected)
            }
        }
        fields["SpyderSupportURL"] = origin + "/legacy"
        fields["SpyderDeletionDays"] = 7
        guard let old = SpyderOperator.parse(fields, source: .signedPilot) else { fatalError("Missing pilot") }
        precondition(SpyderOperator.parse(fields) == nil)
        precondition(SpyderOperator.resolve("SpyderSupportURL", language: "ru", profile: old)?.absoluteString == origin + "/legacy")
        precondition(SpyderOperator.resolve("SpyderSupportURL", language: "../other", profile: nil)?.absoluteString == site + "/en/support")

        let id = String(repeating: "a", count: 32)
        var ledger = SpyderCaseLedger()
        precondition(SpyderDeletionPolicy.canSubmit(nil, immediate: true))
        try ledger.reserve(kind: "delete", match: "delete", id: id, now: 1)
        // Simulate a 503 or lost connection by restarting before a receipt is written.
        ledger = try JSONDecoder().decode(SpyderCaseLedger.self, from: JSONEncoder().encode(ledger)).validated()
        precondition(ledger.openID(kind: "delete", match: "delete") == id)
        precondition(SpyderDeletionPolicy.canSubmit(ledger.entries.first, immediate: true))
        let reviewing = SpyderCaseReceipt(id: id, kind: "delete", state: "reviewing", updated: 2)
        do {
            try SpyderDeletionPolicy.validate(reviewing, action: "delete", immediate: true)
            fatalError("In-progress response treated as final")
        } catch SpyderCaseError.invalidReceipt {}
        try SpyderDeletionPolicy.validate(reviewing, action: "delete", immediate: false)
        try SpyderDeletionPolicy.validate(reviewing, action: "status", immediate: true)
        try ledger.record(reviewing)
        precondition(ledger.openID(kind: "delete", match: "delete") == id)
        precondition(SpyderDeletionPolicy.canSubmit(ledger.entries.first, immediate: true))
        precondition(!SpyderDeletionPolicy.canSubmit(ledger.entries.first, immediate: false))
        let deleted = SpyderCaseReceipt(id: id, kind: "delete", state: "deleted", updated: 3)
        try SpyderDeletionPolicy.validate(deleted, action: "delete", immediate: true)
        try ledger.record(deleted)
        precondition(!SpyderDeletionPolicy.canSubmit(ledger.entries.first, immediate: true))
        precondition(ledger.openID(kind: "delete", match: "delete") == nil)
        precondition(ledger.entries.count == 1)
        precondition(!SpyderDeletionPolicy.canSubmit(.init(id: id, kind: "report", match: "x", created: 1), immediate: true))
        print("PASS immediate deletion")
    }
}
