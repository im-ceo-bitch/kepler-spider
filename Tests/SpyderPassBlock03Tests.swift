import XCTest
@testable import Console

final class SpyderPassBlock03Tests: XCTestCase {
    func testLegacyRecordWithoutNewFieldsDecodes() throws {
        let record = SpyderIDRecord(kind: .notes, title: "Legacy", note: "secret")
        let bytes = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(SpyderIDRecord.self, from: bytes)
        XCTAssertNil(decoded.privateNote); XCTAssertNil(decoded.recognizedText); XCTAssertTrue(decoded.sensitiveNote)
        XCTAssertEqual(decoded, record)
    }
    func testLocalSearchExcludesSecretsAndFindsOptInNotes() {
        var account = SpyderIDRecord(kind: .passwords, title: "GitHub", username: "test", password: "veryuniquevalue")
        account.note = "notasearchword"
        var secret = SpyderIDRecord(kind: .notes, title: "Token", note: "veryuniquevalue"); secret.privateNote = true
        var note = SpyderIDRecord(kind: .notes, title: "Regular", note: "veryuniquevalue"); note.privateNote = false
        XCTAssertEqual(PassSearch.results([account, secret, note], query: "veryuniquevalue").map(\.id), [note.id])
        XCTAssertTrue(PassSearch.results([account], query: "notasearchword").isEmpty)
        XCTAssertEqual(PassSearch.results([account], query: "найди пароль GitHub").map(\.id), [account.id])
    }
    func testPortableMetadataFullRoundTripAndAssetsExcludesOCR() throws {
        var document = SpyderIDRecord(kind: .documents, title: "Agreement", note: "Private note")
        document.fileData = Data([1,2,3]); document.fileName = "agreement.pdf"
        document.searchDescription = "Legal"; document.recognizedText = "Confidential OCR"
        let key = try PassPortable.key(PassPortable.newKey())
        let full = try PassPortable.archive([document], scope: .full, key: key)
        XCTAssertEqual(try PassPortable.readArchive(full, key: key).materialize(), [document])
        let assets = try PassArchive([document], scope: .assets).materialize()
        XCTAssertNil(assets.first?.recognizedText); XCTAssertNil(assets.first?.searchDescription)
        XCTAssertEqual(assets.first?.note, ""); XCTAssertEqual(assets.first?.fileData, document.fileData)
        let records = try PassArchive([document], scope: .records).materialize()
        XCTAssertEqual(records.first?.kind, .notes); XCTAssertNil(records.first?.fileData)
        XCTAssertTrue(records.first?.note.contains("Confidential OCR") == true)
        XCTAssertTrue(records.first?.sensitiveNote == true)
    }
}
