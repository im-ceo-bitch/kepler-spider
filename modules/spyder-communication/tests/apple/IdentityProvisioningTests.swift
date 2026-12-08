import Foundation

private actor Verifier {
    var height: UInt64 = 0
    var activated = false
    var batches = 0
    var wrongHeight = false
    var rejectSnapshot = false
    func setReject() { rejectSnapshot = true }
    func state() -> (UInt64, Bool, Int) { (height, activated, batches) }
    func run(_ data: Data) throws -> Data {
        let p = try JSONSerialization.jsonObject(with: data) as! [String:Any]
        let value: Any
        switch p["op"] as! String {
        case "chain_height": value = height
        case "follow_chain":
            let batch = p["evidence"] as! [String]; precondition(!batch.isEmpty && batch.count <= 128)
            var h = height
            for item in batch { guard item == "\(h+1)" else { throw SpyderIdentityProofSource.Failure.invalidProof }; h += 1 }
            height = h; batches += 1; activated = false; value = wrongHeight ? h + 1 : h
        case "update_chain":
            guard !rejectSnapshot, p["snapshot"] as? String == "snapshot-\(height)" else { throw SpyderIdentityProofSource.Failure.invalidProof }
            activated = true; value = NSNull()
        default: preconditionFailure()
        }
        return try JSONSerialization.data(withJSONObject:["ok":true,"value":value])
    }
}
@main struct IdentityProvisioningTests {
    struct Vector: Decodable { let signed_binding: SignedCommunicationDeviceBinding; let signing_bytes_hex: String }
    static func source(_ host: String, target: UInt64, corrupt: Bool = false, stale: Bool = false) throws -> SpyderIdentityProofSource {
        try SpyderIdentityProofSource(origin: URL(string:"https://\(host)")!) { url, limit in
            precondition(url.host == host)
            if url.path == "/v1/identity/snapshot" {
                precondition(limit == 36 * 1024 * 1024)
                return try JSONSerialization.data(withJSONObject:["height":target,"snapshot":stale ? "wrong" : "snapshot-\(target)","proof_required":true])
            }
            precondition(url.path.hasPrefix("/v1/identity/evidence/") && limit == 4 * 1024 * 1024)
            return Data((corrupt ? "bad" : url.lastPathComponent).utf8)
        }
    }
    @MainActor static func mustFail(_ f: () async throws -> Void) async {
        do { try await f(); preconditionFailure("unexpected success") } catch {}
    }
    static func main() async throws {
        let vector = try JSONDecoder().decode(Vector.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        let bytes = try vector.signed_binding.binding.signingBytes()
        precondition(CommunicationDeviceBinding.hex(bytes) == vector.signing_bytes_hex)
        let invalid = CommunicationDeviceBinding(chainID:"a",genesisHash:String(repeating:"a",count:64),identityID:String(repeating:"b",count:64),deviceKey:String(repeating:"c",count:64),transportPublicKey:String(repeating:"b",count:64),signalIdentity:"05"+String(repeating:"1",count:64),issuedMS:0,expiresMS:1)
        do { _ = try invalid.signingBytes(); preconditionFailure() } catch {}
        let v = Verifier(); let bad = try source("bad.example",target:260,corrupt:true); let good = try source("good.example",target:260)
        let sync = try SpyderIdentityProofSync(sources:[bad,good],maxBlocks:512,command:{ try await v.run($0) })
        let h = try await sync.synchronize(); precondition(h == 260)
        let a = await v.state(); precondition(a.0 == 260 && a.1 && a.2 == 3)
        let h2 = try await sync.synchronize(); precondition(h2 == 260)
        let b = await v.state(); precondition(b.2 == 3)
        let stale = try source("stale.example",target:259)
        let staleSync = try SpyderIdentityProofSync(sources:[stale],command:{try await v.run($0)})
        await mustFail { _ = try await staleSync.synchronize() }
        let limited = Verifier(); let target = try source("budget.example",target:5)
        let first = try SpyderIdentityProofSync(sources:[target],maxBlocks:2,command:{try await limited.run($0)})
        await mustFail { _ = try await first.synchronize() }
        let mid = await limited.state(); precondition(mid.0 == 2 && !mid.1)
        let second = try SpyderIdentityProofSync(sources:[target],maxBlocks:3,command:{try await limited.run($0)})
        let h3 = try await second.synchronize(); precondition(h3 == 5)
        let rejected = Verifier(); await rejected.setReject()
        let noTrust = try SpyderIdentityProofSync(sources:[target],command:{try await rejected.run($0)})
        await mustFail { _ = try await noTrust.synchronize() }
        let rejectedState = await rejected.state(); precondition(rejectedState.0 == 5 && !rejectedState.1)
        for url in ["http://a.example", "https://a.example/path", "https://u:p@a.example", "https://a.example/?x=1"] {
            do { _ = try SpyderIdentityProofSource(origin:URL(string:url)!); preconditionFailure() } catch {}
        }
        do { _ = try SpyderIdentityProofSync(sources:[good,good],command:{try await v.run($0)}); preconditionFailure() } catch {}
        print("PASS identity provisioning: canonical Rust vector, independent source failover, 128-block batches, resume, stale snapshot, rejected snapshot, origin validation (test verifier)")
    }
}
