import Foundation

@main struct SignatureBlock06Driver {
    typealias P=SpyderSignaturePolicy
    struct Vector:Decodable{let receipt:P.Receipt;let canonicalHex:String;let documentHex:String}
    static func main()throws{
        let data=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let vector=try JSONDecoder().decode(Vector.self,from:data)
        let proof=vector.receipt.proof
        precondition(proof.valid && vector.receipt.valid)
        let canonical=try proof.canonical()
        precondition(P.hex(canonical)==vector.canonicalHex)
        let export=try vector.receipt.publicJSON()
        guard case .web(let decoded)=try P.decodeEvidence(export) else{fatalError("wrong protocol")}
        precondition(decoded==vector.receipt)
        let json=try JSONSerialization.jsonObject(with:export) as! [String:Any]
        precondition(json["revokedAt"] is NSNull)
        let business=P.Business(spaceId:String(repeating:"a",count:32),space:proof.space!,title:proof.business!,version:1)
        let context=P.Context(handle:proof.handle,businesses:[business])
        precondition(proof.matches(context,business:business,fingerprint:proof.fingerprint,publicKey:proof.publicKey,now:proof.createdAt+10))
        precondition(!proof.matches(context,business:nil,fingerprint:proof.fingerprint,publicKey:proof.publicKey,now:proof.createdAt+10))
        precondition(!proof.matches(context,business:business,fingerprint:proof.fingerprint,publicKey:proof.publicKey,now:proof.createdAt+601))
        precondition(!proof.matches(context,business:business,fingerprint:.init(digest:String(repeating:"a",count:64),bytes:proof.bytes),publicKey:proof.publicKey,now:proof.createdAt))
        let good="https://id.spyder.ac/verify/"+proof.receiptId
        precondition(P.parseVerification(good)==proof.receiptId)
        for bad in [good+"?x=1",good+"#x",good+"/",good.replacingOccurrences(of:"https",with:"http"),good.replacingOccurrences(of:"id.spyder.ac",with:"id.spyder.ac.evil.com"),good.replacingOccurrences(of:"id.spyder.ac",with:"evil@id.spyder.ac")] {precondition(P.parseVerification(bad)==nil)}
        var malformed=json;malformed["unknown"]=true
        do{_=try P.decodeEvidence(JSONSerialization.data(withJSONObject:malformed));fatalError("unknown field accepted")}catch{}
        malformed=json;malformed.removeValue(forKey:"revokedAt")
        do{_=try P.decodeEvidence(JSONSerialization.data(withJSONObject:malformed));fatalError("missing null accepted")}catch{}
        let local=P.LocalProof(protocol:P.localProtocol,receiptId:proof.receiptId,digest:proof.digest,bytes:proof.bytes,createdAt:proof.createdAt,publicKey:proof.publicKey)
        let localBytes=try local.canonical();precondition(local.valid && localBytes != canonical)
        let localReceipt=P.LocalReceipt(proof:local,signature:vector.receipt.signature,commitment:vector.receipt.commitment,identity:"device-key",anchor:"not-anchored")
        guard case .local=try P.decodeEvidence(JSONEncoder().encode(localReceipt)) else{fatalError("local format confused with Web")}
        precondition(P.label("  Document  ")=="Document" && P.label("A\nB")==nil)
        print("PASS exact Web canonical UTF-8, strict receipt shapes, challenge binding, local protocol separation and URL policy")
    }
}
