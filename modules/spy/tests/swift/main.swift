import Foundation
func check(_ value: @autoclosure () -> Bool) { precondition(value()) }
let file = URL(fileURLWithPath: CommandLine.arguments[1])
let expected = try Data(contentsOf: file)
let entries = [SpyEntry(name: "Договор.txt", mediaType: "text/plain", data: Data("SPY-TEST-CONTENT-NEVER-PLAINTEXT".utf8)), SpyEntry(name: "blob.bin", mediaType: "application/octet-stream", data: Data((0...255).map(UInt8.init))), SpyEntry(name: "empty.txt", mediaType: "text/plain", data: Data())]
let encoded = try SpyCodec.encode(entries)
check(encoded == expected)
let decoded = try SpyCodec.decode(encoded)
check(decoded.count == entries.count)
for (a,b) in zip(entries,decoded) { check(a.name == b.name && a.mediaType == b.mediaType && a.data == b.data) }
for size in 0..<encoded.count {
    do { _ = try SpyCodec.decode(Data(encoded.prefix(size))); fatalError("accepted truncation") }
    catch { }
}
var extra = encoded; extra.append(0)
do { _ = try SpyCodec.decode(extra); fatalError("accepted trailing bytes") } catch { }
var bad = encoded; bad.replaceSubrange(6..<14, with: Data(repeating: 255,count:8))
do { _ = try SpyCodec.decode(bad); fatalError("accepted overflow") } catch { }
print("Swift codec: exact Python bytes, roundtrip, all truncations, appended data and overflow rejected")
func reject(_ action: () throws -> Void) { do { try action(); fatalError("unexpected acceptance") } catch {} }
for name in ["", ".", "..", "../x", "a/b", "a\\b", "C:x", "x\u{0085}y", "a\n", String(repeating:"a",count:256)] {
    reject { _ = try SpyCodec.encode([SpyEntry(name:name,mediaType:"text/plain",data:Data())]) }
}
for mime in ["a", "a/", "/b", "a/b/c", "TEXT/plain", "a/б", "a/b\n"] {
    reject { _ = try SpyCodec.encode([SpyEntry(name:"x",mediaType:mime,data:Data())]) }
}
reject { _ = try SpyCodec.encode([entries[0],entries[0]]) }
let distinct = [SpyEntry(name:"é",mediaType:"a/b",data:Data()), SpyEntry(name:"e\u{0301}",mediaType:"a/b",data:Data())]
let distinctBytes = try SpyCodec.encode(distinct)
let distinctDecoded = try SpyCodec.decode(distinctBytes)
check(distinctDecoded.count == 2)
check(Data(distinctDecoded[0].name.utf8) != Data(distinctDecoded[1].name.utf8))
let fixtureDir = URL(fileURLWithPath:CommandLine.arguments[2])
for (name, profile) in [("password-v1.spy", SpyCodec.Profile.password), ("identity-v1.spy", SpyCodec.Profile.identity)] {
    let blob = try Data(contentsOf: fixtureDir.appendingPathComponent(name))
    let actual = try SpyCodec.inspect(blob); check(actual == profile)
    for n in 0..<blob.count { reject { _ = try SpyCodec.inspect(Data(blob.prefix(n))) } }
    var trailing = blob; trailing.append(0); reject { _ = try SpyCodec.inspect(trailing) }
    for i in [0,8,9,10,11,12,19] { var invalid = blob; invalid[i] ^= 0x80; reject { _ = try SpyCodec.inspect(invalid) } }
}
var rng: UInt32 = 0x12345678
for n in 0..<4096 {
    var bytes = Data()
    for _ in 0..<(n%512) { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; bytes.append(UInt8(truncatingIfNeeded:rng)) }
    _ = try? SpyCodec.inspect(bytes); _ = try? SpyCodec.decode(bytes)
}
print("Swift hardening: metadata, byte-exact Unicode names, both header profiles, 4096 seeded malformed buffers")
#if canImport(CryptoKit)
let raw = try Data(contentsOf: fixtureDir.appendingPathComponent("identity-v1.json"))
let vector = try JSONSerialization.jsonObject(with: raw) as! [String:Any]
let id = vector["identity_id"] as! String, text = vector["card_base64"] as! String
let card = try SpyRecipientCard.parse(text, expectedID:id)
check(card.encryptionKey.map{String(format:"%02x",$0)}.joined() == vector["public_hex"] as! String)
reject { _ = try SpyRecipientCard.parse(text, expectedID:String(repeating:"0",count:64)) }
for i in 0..<136 { var bytes=Data(base64Encoded:text)!; bytes[i] ^= 1; reject { _ = try SpyRecipientCard.parse(bytes.base64EncodedString(), expectedID:id) } }
print("Apple CryptoKit signed recipient-card fixture passed")
#endif
