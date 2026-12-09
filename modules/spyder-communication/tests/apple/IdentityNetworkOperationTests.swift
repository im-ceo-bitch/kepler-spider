import Foundation
@main struct IdentityNetworkOperationTests {
    struct Vector: Decodable { let payload: IdentityNetworkOperation; let bytes: String; let proof: String }
    struct Fixture: Decodable { let genesis: String; let identity: String; let device: String; let controller: String; let height: UInt64; let vectors: [Vector] }
    static func reject(_ f: () throws -> Void) { do { try f(); preconditionFailure("unexpected acceptance") } catch {} }
    static func main() throws {
        let f = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: "docs/unified-account/network-operation-vectors.json")))
        for vector in f.vectors {
            let p = vector.payload
            let bytes = try p.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.identity, expectedDevice: f.device, expectedController: f.controller, expectedName: "asis", height: f.height)
            precondition(IdentityNetworkOperation.hex(bytes) == vector.bytes)
            precondition(IdentityNetworkOperation.hex(IdentityNetworkOperation.proofBytes(bytes)) == vector.proof)
            reject { _ = try p.signingBytes(expectedGenesis: f.device, expectedIdentity: f.identity, expectedDevice: f.device, expectedController: f.controller, expectedName: "asis", height: f.height) }
            reject { _ = try p.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.device, expectedDevice: f.device, expectedController: f.controller, expectedName: "asis", height: f.height) }
            reject { _ = try p.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.identity, expectedDevice: f.device, expectedController: f.controller, expectedName: "asis", height: f.height + 1) }
        }
        reject { _ = try f.vectors[0].payload.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.identity, expectedDevice: f.device, expectedController: String(repeating: "44", count: 32), expectedName: nil, height: f.height) }
        reject { _ = try f.vectors[1].payload.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.identity, expectedDevice: String(repeating: "44", count: 32), expectedController: f.controller, expectedName: nil, height: f.height) }
        reject { _ = try f.vectors[2].payload.signingBytes(expectedGenesis: f.genesis, expectedIdentity: f.identity, expectedDevice: f.device, expectedController: f.controller, expectedName: "other", height: f.height) }
        let name = try IdentityNetworkOperation.label(" ASIS.SPYDER "); precondition(name == "asis")
        for bad in ["admin", "xn--abc", "-abc", "abc-", "ab", "a_b", "аsis", "a.b", "spyder", String(repeating: "x", count: 33)] { reject { _ = try IdentityNetworkOperation.label(bad) } }
        print("PASS network identity canonical bytes: 3 operation/proof vectors, wrong context and 10 invalid names rejected")
    }
}
