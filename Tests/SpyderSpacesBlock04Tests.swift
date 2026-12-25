import XCTest
import UIKit
@testable import Console

final class SpyderSpacesBlock04Tests: XCTestCase {
    @MainActor func testLocalDraftLifecycleAndAccountIsolation() throws {
        typealias P = SpyderSpacePolicy
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spyder-spaces-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = String(repeating:"a",count:64), different = String(repeating:"b",count:64)
        let store = try SpyderSpaceLocalStore(identity:id,storageRoot:root)
        let other = try SpyderSpaceLocalStore(identity:different,storageRoot:root)
        let created = try store.create(slug:"personal",content:.init(title:"Test",template:.pure))
        XCTAssertEqual(created.version,1)
        XCTAssertEqual(try other.list(),[])
        XCTAssertThrowsError(try store.create(slug:"personal",content:.init(title:"Duplicate",template:.pure)))
        var draft = created.draft
        draft.content.bio = "Kept locally"
        let saved = try store.save(expected:created,draft:draft,staged:[:])
        XCTAssertEqual(saved.version,2)
        XCTAssertThrowsError(try store.save(expected:created,draft:draft,staged:[:]))
        XCTAssertEqual(try store.list(),[saved])
        try store.archive(expected:saved,archived:true)
        let archived = try XCTUnwrap(store.list().first)
        XCTAssertTrue(archived.archived)
        XCTAssertEqual(archived.draft.visibility,.private)
        XCTAssertThrowsError(try store.save(expected:archived,draft:draft,staged:[:]))
        try store.archive(expected:archived,archived:false)
        let restored = try XCTUnwrap(store.list().first)
        XCTAssertFalse(restored.archived)
        XCTAssertEqual(restored.draft.content.bio,"Kept locally")
        XCTAssertThrowsError(try store.deleteArchived(expected:restored))
        try store.archive(expected:restored,archived:true)
        try store.deleteArchived(expected:XCTUnwrap(store.list().first))
        XCTAssertEqual(try store.list(),[])
        XCTAssertEqual(try other.list(),[])
    }

    @MainActor func testImagesAndCorruptIndexFailClosed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("spyder-spaces-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let id = String(repeating:"c",count:64)
        let store = try SpyderSpaceLocalStore(identity:id,storageRoot:root)
        let original = UIGraphicsImageRenderer(size:CGSize(width:32,height:32)).image { context in
            UIColor.red.setFill(); context.fill(CGRect(x:0,y:0,width:32,height:32))
        }
        let image = try SpyderSpaceImage.prepare(XCTUnwrap(original.pngData()))
        let token = SpyderSpaceImage.token(image)
        XCTAssertTrue(SpyderSpaceImage.isJPEG(image))
        XCTAssertNotNil(SpyderSpaceImage.preview(image))
        XCTAssertFalse(SpyderSpaceImage.isJPEG(Data([0xff,0xd8,0xff])))
        let created = try store.create(slug:"business",content:.init(title:"Demo"))
        var draft = created.draft
        var studio = SpyderSpacePolicy.Studio(); studio.avatar = token; draft.content.studio=studio
        XCTAssertThrowsError(try store.save(expected:created,draft:draft,staged:[:]))
        let saved = try store.save(expected:created,draft:draft,staged:[token:image])
        XCTAssertEqual(try store.assets(for:saved),[token:image])
        XCTAssertThrowsError(try store.assets(for:created))
        let index = root.appendingPathComponent(id).appendingPathComponent("index.json")
        let corruption = Data("invalid".utf8)
        try corruption.write(to:index,options:.atomic)
        XCTAssertThrowsError(try store.create(slug:"new",content:.init(title:"Test")))
        XCTAssertEqual(try Data(contentsOf:index),corruption)
    }
}
