import XCTest
import CryptoKit
@testable import Console

final class SpyderPassBlock02Tests: XCTestCase {
    private func examples() -> [SpyderIDRecord] {
        var password = SpyderIDRecord(kind: .passwords); password.title = "Account"; password.username = "synthetic"; password.password = "test-only secret"
        var document = SpyderIDRecord(kind: .documents); document.title = "File"; document.fileName = "test.pdf"; document.note = "OCR text"; document.fileData = Data([1, 2, 3])
        return [password, document]
    }
    func testScopesAndIntegrity() throws {
        let records = examples(); let key = SymmetricKey(size: .bits256)
        let full = try PassPortable.archive(records, scope: .full, key: key)
        XCTAssertEqual(try PassPortable.readArchive(full, key: key).materialize(), records)
        XCTAssertNil(full.range(of: Data("test-only secret".utf8)))
        let text = try PassPortable.readArchive(PassPortable.archive(records, scope: .records, key: key), key: key)
        XCTAssertTrue(text.assets.isEmpty); XCTAssertEqual(try text.materialize().last?.kind, .notes)
        let assets = try PassPortable.readArchive(PassPortable.archive(records, scope: .assets, key: key), key: key)
        XCTAssertEqual(assets.records.count, 1); XCTAssertEqual(try assets.materialize().first?.fileData, Data([1,2,3])); XCTAssertEqual(assets.records.first?.note, "")
        XCTAssertThrowsError(try PassPortable.readArchive(full, key: SymmetricKey(size: .bits256)))
        var damaged = full; damaged[damaged.count - 1] ^= 1
        XCTAssertThrowsError(try PassPortable.readArchive(damaged, key: key))
        XCTAssertThrowsError(try PassPortable.open(PassArchive.self, full, key: key, domain: "cloud"))
    }
    func testDriveReusesUnchangedObjectsAndRetainsEarlierSnapshot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: root) }
        let key = SymmetricKey(size: .bits256); let initial = examples()
        let first = try PassDrive.write(initial, root: root, key: key); XCTAssertEqual(first.written, 2)
        var changed = initial; changed[0].password = "new test secret"
        let second = try PassDrive.write(changed, root: root, key: key); XCTAssertEqual(second.written, 1); XCTAssertEqual(second.reused, 1)
        let folder = root.appendingPathComponent("SpyderPass")
        XCTAssertEqual(try PassDrive.readManifest(folder.appendingPathComponent(first.manifest), key: key), initial)
        XCTAssertEqual(try PassDrive.readManifest(folder.appendingPathComponent(second.manifest), key: key), changed)
        XCTAssertThrowsError(try PassDrive.write(changed, root: root, key: SymmetricKey(size: .bits256)))
    }
    func testDuplicateIDsRejected() throws {
        let items = examples()
        XCTAssertThrowsError(try PassPortable.archive([items[0], items[0]], scope: .full, key: SymmetricKey(size: .bits256)))
    }
}
