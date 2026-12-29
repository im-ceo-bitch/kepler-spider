import Foundation

@main struct CaseChecks {
    static func rejects<T>(_ f: () throws -> T) {
        do { _ = try f(); preconditionFailure("Unexpected acceptance") } catch {}
    }
    static func main() throws {
        let owner = String(repeating: "1", count: 64)
        let target = String(repeating: "2", count: 64)
        let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
        let c = String(repeating: "c", count: 32), origin = "https://support.spyder.ac"
        let clock: Int64 = 1_800_000_000
        let end = clock + 30 * 86400
        let bad = ["https://host", "https://.ac", "https://127.0.0.1", "https://u:p@a.co",
                   "https://service.example.com", "https://a.co:443", "https://a.co/t?x", "https://a.co/..",
                   "https://a.co/./x", "https://a.co/#section", "https://a.co///", "https://a.co/%2e",
                   "https://a.co\n", " http://a.co", "http://a.co", "https://a.co\\host", "https://a.co/ф"]
        for s in bad { precondition(!SpyderCaseRequest.validWebAddress(s, originOnly: false)) }
        precondition(SpyderCaseRequest.validWebAddress(origin + "/legal/privacy.html", originOnly: false))
        precondition(!SpyderCaseRequest.validWebAddress(origin + "/", originOnly: true))
        var profile: [String:Any] = ["SpyderCaseOrigin": origin, "SpyderDeletionDays": 10,
            "SpyderSupportURL": origin + "/help", "SpyderTermsURL": origin + "/terms",
            "SpyderPrivacyURL": origin + "/privacy"]
        for days in [1, 10, 30] {
            profile["SpyderDeletionDays"] = days
            precondition(SpyderOperator.parse(profile, source: .signedPilot)?.days == days)
            precondition(SpyderOperator.parse(profile) == nil)
        }
        for value: Any in [true as Any, "0" as Any, 31 as Any, -1 as Any, 0.0 as Any, 1.5 as Any] {
            profile["SpyderDeletionDays"] = value
            precondition(SpyderOperator.parse(profile) == nil)
            precondition(SpyderOperator.parse(profile, source: .signedPilot) == nil)
        }
        profile["SpyderDeletionDays"] = 0
        precondition(SpyderOperator.parse(profile)?.days == 0)
        precondition(SpyderOperator.parse(profile, source: .signedPilot)?.days == 0)
        profile["secret"] = "reject"
        precondition(SpyderOperator.parse(profile) == nil)
        profile.removeValue(forKey: "secret")
        profile.removeValue(forKey: "SpyderSupportURL")
        precondition(SpyderOperator.parse(profile) == nil)
        let erase = try SpyderCaseRequest(origin: origin, action: "delete", owner: owner, id: a)
        let device = try SpyderCaseRequest(origin: origin, action: "report", owner: owner, id: b, target: target, reason: "spam")
        rejects { try erase.fields(device: owner, certificate: owner + owner, seconds: clock) }
        rejects { try device.fields(device: "-", certificate: "-", seconds: clock) }
        rejects { try SpyderCaseRequest(origin: origin, action: "delete", owner: owner, id: a, target: target) }
        rejects { try SpyderCaseRequest(origin: origin, action: "delete", owner: owner, id: SpyderCaseRequest.latestDeletion) }
        rejects { try SpyderCaseRequest(origin: origin, action: "report", owner: owner, id: a, target: owner, reason: "spam") }
        rejects { try SpyderCaseRequest(origin: origin, action: "report", owner: owner, id: a, target: target, reason: "spam\ntext") }
        rejects { try SpyderCaseRequest(origin: origin, action: "status", owner: owner, id: a, reason: "spam") }
        var book = SpyderCaseLedger()
        try book.reserve(kind: "delete", match: "delete", id: a, now: clock)
        let restored = try JSONDecoder().decode(SpyderCaseLedger.self, from: JSONEncoder().encode(book)).validated()
        precondition(restored.openID(kind: "delete", match: "delete") == a)
        rejects { try book.reserve(kind: "delete", match: "delete", id: b, now: clock) }
        let pending = SpyderCaseReceipt(id: a, kind: "delete", state: "received", updated: clock)
        try book.record(pending)
        try book.record(.init(id: a, kind: "delete", state: "reviewing", updated: clock))
        rejects { try book.record(pending) }
        rejects { try book.record(.init(id: a, kind: "report", state: "resolved", updated: clock + 1)) }
        rejects { try book.record(.init(id: b, kind: "delete", state: "deleted", updated: clock + 1)) }
        let other = SpyderCaseReceipt(id: b, kind: "delete", state: "declined", updated: clock + 1)
        try book.record(other, restoring: true)
        precondition(book.entries.first?.id == b && book.openID(kind: "delete", match: "delete") == nil)
        try book.reserve(kind: "delete", match: "delete", id: c, now: clock + 1)
        book.retireMissing(id: c, now: clock + 2)
        precondition(book.openID(kind: "delete", match: "delete") == c)
        book.retireMissing(id: c, now: end + 1)
        precondition(book.entries.first?.id == b)
        try book.reserve(kind: "report", match: "subject", id: a, now: clock)
        let answered = SpyderCaseReceipt(id: a, kind: "report", state: "resolved", updated: clock)
        try book.record(answered)
        try book.record(answered)
        rejects { try book.record(.init(id: a, kind: "report", state: "declined", updated: clock + 5)) }
        precondition(book.openID(kind: "report", match: "subject") == nil)
        book.trim(now: end + 2)
        precondition(book.entries.isEmpty)
        let bytes = try JSONEncoder().encode(answered)
        rejects { try SpyderCaseReceipt.decode(bytes, expectedID: b, kind: "report") }
        rejects { try SpyderCaseReceipt.decode(bytes, expectedID: a, kind: "delete") }
        rejects { try SpyderCaseReceipt.decode(Data(repeating: 0, count: 1025), expectedID: a, kind: "report") }
        rejects { try SpyderCaseReceipt.decode(Data("{\"id\":\"\(a)\",\"kind\":\"report\",\"state\":\"deleted\",\"updated\":1}".utf8), expectedID: a, kind: "report") }
        print("PASS case policy, receipts, restart, two devices, expiry")
    }
}
