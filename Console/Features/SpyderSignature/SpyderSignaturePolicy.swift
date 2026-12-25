import Foundation

/// Protocol and canonical bytes shared with Web v07. A separate local format
/// intentionally cannot be confused with a server-issued receipt.
enum SpyderSignaturePolicy {
    static let origin="https://id.spyder.ac"
    static let maxDocumentBytes:Int64=52_428_800
    static let maxReceiptBytes=24_576
    static let maxTime:Int64=253_402_300_799
    static let webProtocol="spyder-signature-v1"
    static let localProtocol="spyder-local-signature-v1"
    enum Failure:Error,Equatable {case invalid,limit,unavailable,changed,denied,corrupt,revoked,uncertain}
    static func hex(_ data:Data)->String{data.map{String(format:"%02x",$0)}.joined()}
    static func unhex(_ s:String,count:Int)->Data?{
        let bytes=Array(s.utf8)
        guard bytes.count==count*2 else{return nil}
        func nibble(_ b:UInt8)->UInt8?{switch b{case 48...57:return b-48;case 97...102:return b-87;default:return nil}}
        var out=Data();out.reserveCapacity(count)
        for i in stride(from:0,to:bytes.count,by:2){guard let a=nibble(bytes[i]),let b=nibble(bytes[i+1]) else{return nil};out.append(a*16+b)}
        return out
    }
    static func id(_ s:String)->Bool{unhex(s,count:16) != nil}
    static func digest(_ s:String)->Bool{unhex(s,count:32) != nil}
    static func key(_ s:String)->Bool{unhex(s,count:65)?.first == 4}
    static func time(_ n:Int64)->Bool{n>0 && n<=maxTime}
    static func now()->Int64{Int64(Date().timeIntervalSince1970)}
    static func label(_ s:String)->String?{
        let v=s.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !v.isEmpty,v.unicodeScalars.count<=120,v.unicodeScalars.allSatisfy({!CharacterSet.controlCharacters.contains($0)}) else{return nil}
        return v
    }
    static func title(_ s:String)->Bool{!s.isEmpty && s.unicodeScalars.count<=120 && s.unicodeScalars.allSatisfy{!CharacterSet.controlCharacters.contains($0)}}
    struct Fingerprint:Codable,Equatable{
        let digest:String
        let bytes:Int64
        var valid:Bool{SpyderSignaturePolicy.digest(digest) && (1...SpyderSignaturePolicy.maxDocumentBytes).contains(bytes)}
    }
    enum Scope:String,Codable,CaseIterable {case personal,business}
    struct Business:Codable,Equatable,Identifiable{
        let spaceId:String
        let space:String
        let title:String
        let version:Int64
        var id:String{spaceId}
        var valid:Bool{SpyderSpacePolicy.objectID(spaceId) && SpyderSpacePolicy.slug(space) && SpyderSignaturePolicy.title(title) && SpyderSpacePolicy.version(version)}
    }
    struct Context:Codable,Equatable{
        let handle:String
        let businesses:[Business]
        var valid:Bool{SpyderSpacePolicy.handle(handle) && businesses.count<=128 && businesses.allSatisfy(\.valid) && Set(businesses.map(\.spaceId)).count==businesses.count}
    }
    struct Proof:Codable,Equatable{
        let `protocol`:String
        let receiptId:String
        let handle:String
        let scope:Scope
        let business:String?
        let space:String?
        let digest:String
        let bytes:Int64
        let createdAt:Int64
        let publicKey:String
        var fingerprint:Fingerprint{.init(digest:digest,bytes:bytes)}
        var valid:Bool{
            guard self.protocol==SpyderSignaturePolicy.webProtocol,SpyderSignaturePolicy.id(receiptId),SpyderSpacePolicy.handle(handle),fingerprint.valid,SpyderSignaturePolicy.time(createdAt),SpyderSignaturePolicy.key(publicKey) else{return false}
            switch scope{case .personal:return business==nil && space==nil
            case .business:return business.map(SpyderSignaturePolicy.title)==true && space.map(SpyderSpacePolicy.slug)==true}
        }
        func canonical()throws->Data{
            guard valid else{throw Failure.invalid}
            return SpyderSignaturePolicy.array([SpyderSignaturePolicy.quote(self.protocol),SpyderSignaturePolicy.quote(receiptId),SpyderSignaturePolicy.quote(handle),SpyderSignaturePolicy.quote(scope.rawValue),business.map(SpyderSignaturePolicy.quote) ?? "null",space.map(SpyderSignaturePolicy.quote) ?? "null",SpyderSignaturePolicy.quote(digest),String(bytes),String(createdAt),SpyderSignaturePolicy.quote(publicKey)])
        }
        func matches(_ expected:Context,business selected:Business?,fingerprint:Fingerprint,publicKey:String,now:Int64)->Bool{
            guard valid,expected.valid,handle==expected.handle,self.fingerprint==fingerprint,self.publicKey==publicKey,
                  SpyderSignaturePolicy.time(now),createdAt<=now+60,createdAt>=now-600 else{return false}
            if let selected{
                return selected.valid && expected.businesses.contains(selected) && scope == .business && space==selected.space &&
                    business.map{Array($0.utf8)==Array(selected.title.utf8)} == true
            }
            return scope == .personal && space==nil && business==nil
        }
    }
    struct Receipt:Codable,Equatable,Identifiable{
        let proof:Proof
        let signature:String
        let revokedAt:Int64?
        let commitment:String
        let identity:String
        let anchor:String
        var id:String{proof.receiptId}
        var valid:Bool{proof.valid && SpyderSignaturePolicy.unhex(signature,count:64) != nil && SpyderSignaturePolicy.digest(commitment) && identity=="local-account" && anchor=="not-anchored" &&
            (revokedAt.map{SpyderSignaturePolicy.time($0) && $0>=proof.createdAt} ?? true)}
        func publicJSON()throws->Data{
            guard valid else{throw Failure.invalid}
            // Web requires explicit nulls for nullable fields.
            var p=try SpyderSignaturePolicy.object(JSONEncoder().encode(proof))
            p["business"]=proof.business.map{$0 as Any} ?? NSNull()
            p["space"]=proof.space.map{$0 as Any} ?? NSNull()
            return try JSONSerialization.data(withJSONObject:["proof":p,"signature":signature,"revokedAt":revokedAt.map{$0 as Any} ?? NSNull(),"commitment":commitment,"identity":identity,"anchor":anchor],options:[.sortedKeys,.withoutEscapingSlashes])
        }
    }
    struct PrivateReceipt:Equatable,Identifiable {
        let label:String
        let receipt:Receipt
        var id:String{receipt.id}
        var valid:Bool{SpyderSignaturePolicy.label(label)==label && receipt.valid}
    }
    struct LocalProof:Codable,Equatable{
        let `protocol`:String
        let receiptId:String
        let digest:String
        let bytes:Int64
        let createdAt:Int64
        let publicKey:String
        var fingerprint:Fingerprint{.init(digest:digest,bytes:bytes)}
        var valid:Bool{self.protocol==SpyderSignaturePolicy.localProtocol && SpyderSignaturePolicy.id(receiptId) && fingerprint.valid && SpyderSignaturePolicy.time(createdAt) && SpyderSignaturePolicy.key(publicKey)}
        func canonical()throws->Data{
            guard valid else{throw Failure.invalid}
            return SpyderSignaturePolicy.array([SpyderSignaturePolicy.quote(self.protocol),SpyderSignaturePolicy.quote(receiptId),SpyderSignaturePolicy.quote(digest),String(bytes),String(createdAt),SpyderSignaturePolicy.quote(publicKey)])
        }
    }
    struct LocalReceipt:Codable,Equatable,Identifiable{
        let proof:LocalProof
        let signature:String
        let commitment:String
        let identity:String
        let anchor:String
        var id:String{proof.receiptId}
        var valid:Bool{proof.valid && SpyderSignaturePolicy.unhex(signature,count:64) != nil && SpyderSignaturePolicy.digest(commitment) && identity=="device-key" && anchor=="not-anchored"}
    }
    enum Evidence:Equatable{case local(LocalReceipt),web(Receipt)
        var fingerprint:Fingerprint{switch self{case .local(let v):return v.proof.fingerprint;case .web(let v):return v.proof.fingerprint}}
        var publicKey:String{switch self{case .local(let v):return v.proof.publicKey;case .web(let v):return v.proof.publicKey}}
        var id:String{switch self{case .local(let v):return v.id;case .web(let v):return v.id}}
    }
    enum RequestState:String,Codable {case pending,closed,completed,expired}
    struct SigningRequest:Codable,Equatable,Identifiable{
        let id:String
        let sender:String
        let recipient:String
        let label:String
        let digest:String
        let bytes:Int64
        let createdAt:Int64
        let expiresAt:Int64
        let state:RequestState
        let receiptId:String?
        var fingerprint:Fingerprint{.init(digest:digest,bytes:bytes)}
        var valid:Bool{
            SpyderSignaturePolicy.id(id) && SpyderSpacePolicy.handle(sender) && SpyderSpacePolicy.handle(recipient) && sender != recipient &&
            SpyderSignaturePolicy.label(label)==label && fingerprint.valid && SpyderSignaturePolicy.time(createdAt) && SpyderSignaturePolicy.time(expiresAt) && expiresAt-createdAt==604800 &&
            ((state == .completed) == (receiptId != nil)) && (receiptId.map(SpyderSignaturePolicy.id) ?? true)
        }
        func maySign(handle:String,fingerprint:Fingerprint,now:Int64)->Bool{
            valid && state == .pending && recipient==handle && self.fingerprint==fingerprint && now>=createdAt-60 && now<expiresAt
        }
    }
    static func verificationURL(_ id:String)->URL?{guard self.id(id) else{return nil};return URL(string:origin+"/verify/"+id)}
    static func parseVerification(_ input:String)->String?{
        let prefix=origin+"/verify/"
        guard input.hasPrefix(prefix) else{return nil}
        let value=String(input.dropFirst(prefix.count))
        return id(value) && verificationURL(value)?.absoluteString==input ? value:nil
    }
    // JSON.stringify/serde_json-compatible UTF-8 strings. Valid inputs contain
    // no control scalars; quote/backslash are escaped without Unicode normalization.
    private static func quote(_ value:String)->String{
        var out="\""
        for scalar in value.unicodeScalars{
            switch scalar.value{case 34:out+="\\\"";case 92:out+="\\\\";default:out.unicodeScalars.append(scalar)}
        }
        return out+"\""
    }
    private static func array(_ parts:[String])->Data{Data(("["+parts.joined(separator:",")+"]").utf8)}
    private static func object(_ data:Data)throws->[String:Any]{
        guard data.count<=maxReceiptBytes,let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw Failure.invalid}
        return raw
    }
    private static let webKeys:Set<String>=["protocol","receiptId","handle","scope","business","space","digest","bytes","createdAt","publicKey"]
    private static let localKeys:Set<String>=["protocol","receiptId","digest","bytes","createdAt","publicKey"]
    private static let receiptKeys:Set<String>=["proof","signature","revokedAt","commitment","identity","anchor"]
    private static func keys(_ raw:Any,_ expected:Set<String>)->Bool{
        guard let object=raw as? [String:Any] else{return false};return Set(object.keys)==expected
    }
    static func decodeProof(_ data:Data)throws->Proof{
        guard keys(try object(data),webKeys) else{throw Failure.invalid}
        let value=try JSONDecoder().decode(Proof.self,from:data);guard value.valid else{throw Failure.invalid};return value
    }
    static func decodeEvidence(_ data:Data)throws->Evidence{
        let raw=try object(data)
        guard let proof=raw["proof"] as? [String:Any],let version=proof["protocol"] as? String else{throw Failure.invalid}
        if version==webProtocol{
            guard keys(raw,receiptKeys),keys(proof,webKeys) else{throw Failure.invalid}
            let v=try JSONDecoder().decode(Receipt.self,from:data);guard v.valid else{throw Failure.invalid};return .web(v)
        }
        if version==localProtocol{
            guard keys(raw,receiptKeys.subtracting(["revokedAt"])),keys(proof,localKeys) else{throw Failure.invalid}
            let v=try JSONDecoder().decode(LocalReceipt.self,from:data);guard v.valid else{throw Failure.invalid};return .local(v)
        }
        throw Failure.invalid
    }
    static func decodeContext(_ data:Data)throws->Context{
        guard data.count<=512*1024,let raw=try JSONSerialization.jsonObject(with:data) as? [String:Any],
              keys(raw,["handle","businesses"]),let list=raw["businesses"] as? [Any],
              list.count<=128,list.allSatisfy({keys($0,["spaceId","space","title","version"])}) else{throw Failure.invalid}
        let value=try JSONDecoder().decode(Context.self,from:data);guard value.valid else{throw Failure.invalid};return value
    }
    private static let requestKeys:Set<String>=["id","sender","recipient","label","digest","bytes","createdAt","expiresAt","state","receiptId"]
    static func decodeRequest(_ data:Data)throws->SigningRequest{
        guard keys(try object(data),requestKeys) else{throw Failure.invalid}
        let value=try JSONDecoder().decode(SigningRequest.self,from:data);guard value.valid else{throw Failure.invalid};return value
    }
    static func decodeRequests(_ data:Data)throws->[SigningRequest]{
        guard data.count<=512*1024,let raw=try JSONSerialization.jsonObject(with:data) as? [Any],raw.count<=256,
              raw.allSatisfy({keys($0,requestKeys)}) else{throw Failure.invalid}
        let list=try JSONDecoder().decode([SigningRequest].self,from:data)
        guard list.allSatisfy(\.valid),Set(list.map(\.id)).count==list.count else{throw Failure.invalid};return list
    }
    static func decodePrivate(_ data:Data)throws->[PrivateReceipt]{
        guard data.count<=512*1024,let rows=try JSONSerialization.jsonObject(with:data) as? [[String:Any]],rows.count<=128 else{throw Failure.limit}
        let values=try rows.map{row->PrivateReceipt in
            var row=row
            guard let label=row.removeValue(forKey:"label") as? String,case .web(let receipt)=try decodeEvidence(JSONSerialization.data(withJSONObject:row)) else{throw Failure.invalid}
            let value=PrivateReceipt(label:label,receipt:receipt)
            guard value.valid else{throw Failure.invalid};return value
        }
        guard Set(values.map(\.id)).count==values.count else{throw Failure.invalid}
        return values
    }
}
