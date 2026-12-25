import XCTest
import CryptoKit
import UIKit
import Vision
@testable import Console

final class SpyderSignatureBlock06Tests: XCTestCase {
    typealias P=SpyderSignaturePolicy
    private struct Vector:Decodable{let receipt:P.Receipt;let canonicalHex:String;let documentHex:String}
    private let vectorJSON = #"""
{
  "receipt": {
    "proof": {
      "protocol": "spyder-signature-v1",
      "receiptId": "0123456789abcdef0123456789abcdef",
      "handle": "aziz-demo",
      "scope": "business",
      "business": "Umar / «Auto» \"Toshkent\" \\  🚘",
      "space": "auto",
      "digest": "6d16f15420bf163d602130af571f31b13c55234cf2e43884c6e9079cf984c5f4",
      "bytes": 48,
      "createdAt": 1760000000,
      "publicKey": "0490a7deb00e05af75d2981fd4973021d84795773e36aa71280bdbba2e62f61cc420cce4176428301163a1a50c5a4eb239818a2cd01d775d88eece7f03606c0460"
    },
    "signature": "d63d12f7c8df474a95e179aed8c92563a5aaaaf10e477b1d6868df7e16dce27fc17804e83cbbac35d15029c8a767eb64498c6cef43b8dea7a8d33f9bd8f01273",
    "revokedAt": null,
    "identity": "local-account",
    "anchor": "not-anchored",
    "commitment": "b3454e80e3365ef97eb54d1eb0aad68081da247562c7784b9c7afb538a7d0e99"
  },
  "canonicalHex": "5b227370796465722d7369676e61747572652d7631222c223031323334353637383961626364656630313233343536373839616263646566222c22617a697a2d64656d6f222c22627573696e657373222c22556d6172202f20c2ab4175746fc2bb205c22546f73686b656e745c22205c5c2020f09f9a98222c226175746f222c2236643136663135343230626631363364363032313330616635373166333162313363353532333463663265343338383463366539303739636639383463356634222c34382c313736303030303030302c2230343930613764656230306530356166373564323938316664343937333032316438343739353737336533366161373132383062646262613265363266363163633432306363653431373634323833303131363361316135306335613465623233393831386132636430316437373564383865656365376630333630366330343630225d",
  "documentHex": "537079646572205369676e61747572652064657465726d696e697374696320646f63756d656e7420746573742076310a"
}
"""#
    func testWebCryptoExactVectorAndTamper() throws {
        let vector=try JSONDecoder().decode(Vector.self,from:Data(vectorJSON.utf8))
        let receipt=vector.receipt
        XCTAssertEqual(P.hex(try receipt.proof.canonical()),vector.canonicalHex)
        XCTAssertTrue(SpyderSignatureCrypto.verifies(.web(receipt)))
        let encoded=try receipt.publicJSON()
        XCTAssertEqual(try P.decodeEvidence(encoded),.web(receipt))
        let doc=try XCTUnwrap(P.unhex(vector.documentHex,count:Int(receipt.proof.bytes)))
        XCTAssertEqual(P.hex(Data(SHA256.hash(data:doc))),receipt.proof.digest)
        var raw=try JSONSerialization.jsonObject(with:encoded) as! [String:Any]
        var proof=raw["proof"] as! [String:Any]
        proof["digest"]=String(repeating:"f",count:64);raw["proof"]=proof
        let changed=try P.decodeEvidence(JSONSerialization.data(withJSONObject:raw))
        XCTAssertFalse(SpyderSignatureCrypto.verifies(changed))
        raw=try JSONSerialization.jsonObject(with:encoded) as! [String:Any];raw["anchor"]="confirmed"
        XCTAssertThrowsError(try P.decodeEvidence(JSONSerialization.data(withJSONObject:raw)))
    }
    private func localReceipt() throws -> P.LocalReceipt{
        // Ephemeral software key ONLY in this test; production uses Secure Enclave.
        let key=P256.Signing.PrivateKey()
        let document=Data("original test".utf8)
        let proof=P.LocalProof(protocol:P.localProtocol,receiptId:try SpyderSignatureCrypto.randomID(),digest:P.hex(Data(SHA256.hash(data:document))),bytes:Int64(document.count),createdAt:1760000000,publicKey:P.hex(key.publicKey.x963Representation))
        let body=try proof.canonical(),signature=P.hex(try key.signature(for:proof.canonical()).rawRepresentation)
        return .init(proof:proof,signature:signature,commitment:try SpyderSignatureCrypto.commitment(body,signature:signature,local:true),identity:"device-key",anchor:"not-anchored")
    }
    @MainActor func testLocalStoreAndFingerprint() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer{try? FileManager.default.removeItem(at:folder)}
        let store=try SpyderSignatureLocalStore(identity:String(repeating:"a",count:64),storageRoot:folder)
        let other=try SpyderSignatureLocalStore(identity:String(repeating:"b",count:64),storageRoot:folder)
        let receipt=try localReceipt()
        XCTAssertTrue(SpyderSignatureCrypto.verifies(.local(receipt)))
        let record=SpyderSignatureLocalStore.Record(label:"Local",receipt:receipt)
        try store.append(record)
        XCTAssertEqual(try store.list(),[record])
        XCTAssertEqual(try other.list(),[])
        XCTAssertThrowsError(try store.append(record))
        let file=folder.appendingPathComponent("original.txt")
        try Data("original test".utf8).write(to:file)
        XCTAssertEqual(try SpyderSignatureCrypto.fingerprint(file),receipt.proof.fingerprint)
        try Data("modified".utf8).write(to:file)
        XCTAssertNotEqual(try SpyderSignatureCrypto.fingerprint(file),receipt.proof.fingerprint)
        try store.remove(record);XCTAssertTrue(try store.list().isEmpty)
        XCTAssertTrue(SpyderSignatureCrypto.verifies(.local(receipt)), "Removing history does not revoke copied evidence")
    }
    #if SPYDER_MESSENGER_V2
    @MainActor func testWebSealContainsVerificationQRAndJSON() throws {
        let vector=try JSONDecoder().decode(Vector.self,from:Data(vectorJSON.utf8))
        let receipt=vector.receipt
        XCTAssertThrowsError(try SpyderSignatureExport.make(.web(receipt),onlineConfirmed:false))
        let exported=try SpyderSignatureExport.make(.web(receipt),onlineConfirmed:true)
        defer{exported.remove()}
        XCTAssertEqual(exported.files.count,2)
        let png=try XCTUnwrap(exported.files.first(where:{$0.pathExtension=="png"}))
        let image=try XCTUnwrap(UIImage(contentsOfFile:png.path)?.cgImage)
        XCTAssertEqual(image.width,1080);XCTAssertEqual(image.height,1350)
        let request=VNDetectBarcodesRequest();request.symbologies=[.qr]
        try VNImageRequestHandler(cgImage:image).perform([request])
        XCTAssertTrue((request.results ?? []).compactMap(\.payloadStringValue).contains(try XCTUnwrap(P.verificationURL(receipt.id)).absoluteString))
        let json=try XCTUnwrap(exported.files.first(where:{$0.pathExtension=="json"}))
        XCTAssertEqual(try SpyderSignatureCrypto.readReceipt(json),.web(receipt))
    }
    #endif
}
