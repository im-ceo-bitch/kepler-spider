import Foundation

@main enum Driver {
    static func main() throws {
        var checks = 0
        func expect(_ condition: @autoclosure () -> Bool, _ name: String) {
            precondition(condition(), name); checks += 1
        }
        let mb = 1024 * 1024
        expect(PassMediaBatch.permits([1], caption: ""), "single")
        expect(PassMediaBatch.permits([10*mb,5*mb], caption: ""), "total bound")
        expect(!PassMediaBatch.permits([10*mb,5*mb+1], caption: ""), "total overflow")
        expect(!PassMediaBatch.permits([10*mb+1], caption: ""), "file overflow")
        expect(!PassMediaBatch.permits([0], caption: ""), "empty file")
        expect(!PassMediaBatch.permits([-1], caption: ""), "negative")
        expect(!PassMediaBatch.permits([Int.max], caption: ""), "integer overflow")
        expect(!PassMediaBatch.permits([], caption: ""), "empty batch")
        expect(PassMediaBatch.permits(Array(repeating: 1, count: 6), caption: ""), "six files")
        expect(!PassMediaBatch.permits(Array(repeating: 1, count: 7), caption: ""), "seven files")
        expect(!PassMediaBatch.permits([1], caption: String(repeating: "x", count: 16385)), "caption limit")
        expect(PassMediaBatch.safeOriginalName("private-folder/secret.docx") == "Original.docx", "safe extension")
        expect(PassMediaBatch.safeOriginalName("private-folder/password.sensitive") == "Original.bin", "unknown extension")
        let bytes = Data([1,2,3,4])
        func build(_ text: String, caption: String = "", codes: [String] = [], partial: Bool = false) -> PassMediaBatch.Result {
            PassMediaBatch.build(data: bytes, evidence: .init(kind: "Media", text: text, name: "private.png", partial: partial, codes: codes), caption: caption, sourceIndex: 1)
        }
        let simple = build("Google\nEmail: sample@example.test\nPassword: Example123!", caption: "для проекта Spider")
        expect(simple.drafts.count == 2, "one account + source")
        expect(simple.drafts[0].record.fileData == bytes, "original preserved")
        expect(simple.drafts[0].record.fileName == "Original.png", "filename sanitized")
        expect(simple.drafts[0].record.privateNote == true, "private source")
        expect(simple.drafts[0].record.recognizedText == nil, "no secret OCR index")
        expect(simple.drafts[1].record.password == "Example123!", "literal secret")
        expect(simple.drafts[1].record.fileData == nil, "one original")
        expect(simple.drafts[1].record.searchDescription == "Project Spider", "project")
        expect(simple.drafts[1].sourceIndex == 1, "source order")
        expect(simple.drafts[1].valid, "valid account")
        let multi = build("Google\nEmail: sample@example.test\nPassword: One!\nGitHub\nUsername: developer\nPassword: Two!")
        expect(multi.drafts.count == 3, "two accounts")
        expect(multi.drafts[1].record.password == "One!", "first password")
        expect(multi.drafts[2].record.username == "developer", "second username")
        expect(multi.drafts[2].record.password == "Two!", "second password")
        expect(multi.drafts[2].record.website == "github.com", "second service")
        let mixed = build("Google\nEmail: sample@example.test\nPassword: One!\n\nGitHub\nAPI key: exampletoken123")
        expect(mixed.drafts.count == 3, "mixed account/API")
        expect(mixed.drafts[2].record.note == "exampletoken123", "api token exact")
        expect(mixed.drafts[2].record.privateNote == true, "api private")
        let ambiguous = build("Google\nEmail: sample@example.test\nPassword: One!\nPassword: Two!")
        expect(ambiguous.drafts.count == 1 && ambiguous.partial, "ambiguous secret no guessing")
        let crossPage = build("Google\nEmail: sample@example.test\u{000C}Password: One!")
        expect(crossPage.drafts.count == 1 && crossPage.partial, "no cross-page credential pairing")
        let separated = build("Google\nEmail: sample@example.test\nPassword\nOne!\n\nGitHub\nUsername: developer\nPassword\nTwo!")
        expect(separated.drafts.count == 3, "separate-line passwords")
        let mixedUnknown = build("Google\nEmail: sample@example.test\nPassword: One!\n\nPassword: Unassigned!")
        expect(mixedUnknown.drafts.count == 2 && mixedUnknown.partial, "partial unmatched block")
        let masked = build("Google\nPassword: ••••••••")
        expect(masked.drafts.count == 1 && masked.partial, "masked password no capture")
        let recovery = build("seed phrase\nGoogle\nPassword: One!")
        expect(recovery.drafts.count == 1 && recovery.drafts[0].record.categoryLabel == "Protected media", "recovery isolated")
        let unknown = build("Password: One!")
        expect(unknown.drafts.count == 1, "unknown service")
        let caption = build("Email: sample@example.test\nPassword: One!", caption: "Google")
        expect(caption.drafts.count == 2, "single service caption")
        let missing = build("GitHub\nPassword: One!")
        expect(missing.drafts.count == 2 && !missing.drafts[1].valid, "missing username review")
        var editable = missing.drafts[1]; editable.record.username = "developer"
        expect(editable.valid, "corrected username")
        editable.record.password = ""; expect(!editable.valid, "empty password")
        editable.selected = false; expect(editable.valid, "deselected incomplete")
        let qr = build("", codes: ["https://example.test/?secret=value", "https://example.test/?secret=value", "other"])
        expect(qr.drafts.count == 3, "QR dedup")
        expect(qr.drafts[1].record.kind == .notes && qr.drafts[1].record.privateNote == true, "QR private note")
        expect(qr.drafts[1].record.note == "https://example.test/?secret=value", "literal QR")
        expect(qr.drafts[1].record.website.isEmpty, "QR not a URL action")
        let many = build("", codes: (0..<12).map { "code\($0)" })
        expect(many.drafts.count == 7 && many.partial, "bounded extraction")
        let doc = build("Invoice 123", partial: true)
        expect(doc.drafts.count == 1 && doc.partial, "partial original retained")
        expect(doc.drafts[0].record.categoryLabel == "Receipt", "document classification")
        expect(doc.drafts[0].record.recognizedText == "Invoice 123", "private OCR text")
        var current: [SpyderIDRecord] = []
        let first = try PassMediaBatch.merge(multi.drafts.map(\.record), into: &current)
        expect(first.count == 3 && current.count == 3, "merge batch")
        let retry = try PassMediaBatch.merge(build("Google\nEmail: sample@example.test\nPassword: One!\nGitHub\nUsername: developer\nPassword: Two!").drafts.map(\.record), into: &current)
        expect(retry == first && current.count == 3, "idempotent retry")
        var changed = multi.drafts[2].record; changed.id = UUID(); changed.password = "New!"
        _ = try PassMediaBatch.merge([changed], into: &current)
        expect(current.count == 4 && current[2].password == "Two!", "never overwrite")
        var collision = changed; collision.password = "Different!"
        do { _ = try PassMediaBatch.merge([collision], into: &current); preconditionFailure("collision accepted") }
        catch SpyderIDFailure.conflict { checks += 1 }
        expect(current.count == 4, "collision preserves state")
        print("PASS \(checks) media batch scenarios")
    }
}
