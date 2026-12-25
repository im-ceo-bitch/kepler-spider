#if SPYDER_MESSENGER_V2
import Foundation
import SwiftUI
import SpyderCore

private final class SignatureNoRedirects:NSObject,URLSessionTaskDelegate{
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){completionHandler(nil)}
}

/// One ephemeral HTTPS client for the explicitly requested Signature session,
/// separate from Spaces and browser grants. No cookies or background sync.
@MainActor final class SpyderSignatureService:ObservableObject{
    typealias P=SpyderSignaturePolicy
    static var enabled:Bool{SpyderUniversalAuthConfiguration.nativeDeviceEnabled && Bundle.main.object(forInfoDictionaryKey:"SpyderReviewedNativeSignature") as? Bool == true}
    @Published private(set) var connected=false
    @Published private(set) var connecting=false
    @Published private(set) var notice=""
    private let coordinator=SpyderUniversalIdentityCoordinator()
    private var auth:SpyderUniversalAuthTransport?
    private var session:URLSession?
    private var grant:SpyderNativeServiceGrant?
    private var ticket:SpyderIdentitySessionTicket?
    private weak var wallet:WalletAccess?
    private let redirects=SignatureNoRedirects()
    private var epoch=UUID()
    private var phase:ScenePhase = .inactive
    private var expiry:Task<Void,Never>?
    private var job:Task<Void,Never>?
    private var inFlight=false
    static func configuration()->URLSessionConfiguration{
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.httpShouldSetCookies=false;config.urlCredentialStorage=nil;config.urlCache=nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest=15;config.timeoutIntervalForResource=35
        return config
    }
    func updatePhase(_ value:ScenePhase){phase=value;if value == .background{clear()}}
    func clear(){
        epoch=UUID();expiry?.cancel();expiry=nil;job?.cancel();job=nil;auth?.cancel();auth=nil
        session?.invalidateAndCancel();session=nil;coordinator.cancel();grant=nil;ticket=nil;wallet=nil;connected=false;connecting=false;inFlight=false
    }
    func connect(wallet:WalletAccess){
        guard Self.enabled,phase == .active,!connecting,!connected,let ticket=wallet.identityTicket else{return}
        clear();self.ticket=ticket;self.wallet=wallet;connecting=true;notice=""
        let token=epoch,transport=SpyderUniversalAuthTransport();auth=transport
        job=Task{@MainActor [weak self] in
            guard let self else{return}
            let current={self.epoch==token && self.phase != .background && !Task.isCancelled && wallet.isCurrentIdentity(ticket,active:true)}
            do{
                let request=try await coordinator.begin(wallet:wallet,active:current)
                guard current() else{throw P.Failure.denied}
                let challenge=try await transport.signatureChallenge(request)
                let signed=try await coordinator.approve(challenge,wallet:wallet,active:current)
                guard current() else{throw P.Failure.denied}
                let response=try await transport.signatureExchange(signed.proof)
                guard current() else{throw P.Failure.denied}
                try response.validateToken()
                try coordinator.acceptSession(response.session,wallet:wallet,active:current(),allowedScopes:UniversalServiceSessionDescriptor.signatureScopes)
                guard coordinator.permitsServiceScope("signatures.read",wallet:wallet,active:current()) else{throw P.Failure.denied}
                let now=try UniversalDeviceLoginChallenge.nowMS()
                guard response.session.expires_ms>now else{throw P.Failure.denied}
                session=URLSession(configuration:Self.configuration());grant=response;connected=true;connecting=false;job=nil
                expiry=Task{@MainActor [weak self] in
                    do{try await Task.sleep(for:.milliseconds(Int64(response.session.expires_ms-now)))}catch{return}
                    guard let self,self.epoch==token else{return}
                    self.clear();self.notice=sidText("Сеанс истёк.","Session expired.","Seans tugadi.")
                }
            }catch{if epoch==token{clear();notice=sidText("Не удалось подтвердить сеанс Signature.","Could not verify the Signature session.","Signature seansi tasdiqlanmadi.")}}
        }
    }
    func disconnect(){
        let bearer=grant?.access_token;clear()
        guard let bearer else{return}
        let token=epoch,transport=SpyderUniversalAuthTransport();auth=transport;connecting=true
        job=Task{@MainActor [weak self] in
            do{try await transport.logout(token:bearer);guard let self,self.epoch==token else{return};self.clear();self.notice=sidText("Сеанс закрыт.","Session closed.","Seans yopildi.")}
            catch{guard let self,self.epoch==token else{return};self.clear();self.notice=sidText("Сеанс закрыт локально; серверный отзыв не подтверждён.","Session closed locally; server revocation not confirmed.","Seans mahalliy yopildi; server tasdig‘i yo‘q.")}
        }
    }
    private func permits(_ scope:String)->Bool{
        guard Self.enabled,connected,phase == .active,let wallet,let ticket,wallet.isCurrentIdentity(ticket,active:true) else{return false}
        return coordinator.permitsServiceScope(scope,wallet:wallet,active:true)
    }
    var writable:Bool{permits("signatures.write")}
    private func pathID(_ id:String)throws->String{guard P.id(id) else{throw P.Failure.invalid};return id}
    private func send(_ method:String,_ path:String,body:Data?=nil,status:Int=200) async throws->Data{
        let scope=method=="GET" ? "signatures.read":"signatures.write"
        guard permits(scope),!inFlight,let grant,let session,let url=URL(string:P.origin+"/api/v1/identity/signatures"+path),
              (body?.count ?? 0)<=8192 else{throw P.Failure.denied}
        let token=epoch
        inFlight=true;defer{if epoch==token{inFlight=false}}
        var request=URLRequest(url:url);request.httpMethod=method;request.httpBody=body
        request.setValue("Bearer "+grant.access_token,forHTTPHeaderField:"Authorization")
        request.setValue(grant.session.session_id,forHTTPHeaderField:"X-Spyder-Session-ID")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        if body != nil{request.setValue("application/json",forHTTPHeaderField:"Content-Type")}
        let (stream,raw)=try await session.bytes(for:request,delegate:redirects)
        guard epoch==token,permits(scope),let response=raw as? HTTPURLResponse,response.url==url else{throw P.Failure.denied}
        if response.statusCode==401{clear();throw P.Failure.denied}
        if response.statusCode==403{throw P.Failure.denied}
        if response.statusCode==409{throw P.Failure.changed}
        if [413,429].contains(response.statusCode){throw P.Failure.limit}
        guard response.statusCode==status,response.value(forHTTPHeaderField:"X-Spyder-Identity-ID")==grant.session.account.identity_id,
              response.value(forHTTPHeaderField:"X-Spyder-Session-ID")==grant.session.session_id,
              Self.noStore(response) else{throw P.Failure.unavailable}
        if status==204{return Data()}
        let limit=512*1024
        guard response.mimeType=="application/json",response.expectedContentLength<=Int64(limit) else{throw P.Failure.invalid}
        var data=Data()
        for try await byte in stream{try Task.checkCancellation();guard data.count<limit else{throw P.Failure.limit};data.append(byte)}
        guard epoch==token,permits(scope),!Task.isCancelled else{throw P.Failure.denied}
        return data
    }
    static func noStore(_ response:HTTPURLResponse)->Bool{
        response.value(forHTTPHeaderField:"Cache-Control")?.lowercased().split(separator:",").contains(where:{$0.trimmingCharacters(in:.whitespaces)=="no-store"}) == true
    }
    func context() async throws->P.Context{
        let data=try await send("GET","/context")
        return try P.decodeContext(data)
    }
    func receipts(expected:P.Context) async throws->[P.PrivateReceipt]{
        let values=try P.decodePrivate(await send("GET",""))
        guard expected.valid,values.allSatisfy({$0.receipt.proof.handle==expected.handle && SpyderSignatureCrypto.verifies(.web($0.receipt))}) else{throw P.Failure.invalid}
        return values
    }
    private struct Prepare:Encodable{let label:String;let digest:String;let bytes:Int64;let spaceId:String?;let requestId:String?;let publicKey:String}
    private struct Complete:Encodable{let signature:String}
    func prepare(label:String,fingerprint:P.Fingerprint,business:P.Business?,request:P.SigningRequest?,expected:P.Context,publicKey:String) async throws->P.Proof{
        guard writable,P.label(label)==label,fingerprint.valid,expected.valid,P.key(publicKey),
              business.map({expected.businesses.contains($0)}) ?? true,
              request.map({$0.maySign(handle:expected.handle,fingerprint:fingerprint,now:P.now())}) ?? true else{throw P.Failure.invalid}
        let input=Prepare(label:label,digest:fingerprint.digest,bytes:fingerprint.bytes,spaceId:business?.spaceId,requestId:request?.id,publicKey:publicKey)
        let body=try JSONEncoder().encode(input)
        let proof=try P.decodeProof(await send("POST","",body:body,status:201))
        guard proof.matches(expected,business:business,fingerprint:fingerprint,publicKey:publicKey,now:P.now()) else{throw P.Failure.changed}
        return proof
    }
    func complete(_ proof:P.Proof,signature:String) async throws->P.Receipt{
        guard proof.valid,P.unhex(signature,count:64) != nil else{throw P.Failure.invalid}
        let candidate=P.Receipt(proof:proof,signature:signature,revokedAt:nil,commitment:try SpyderSignatureCrypto.commitment(proof.canonical(),signature:signature,local:false),identity:"local-account",anchor:"not-anchored")
        guard SpyderSignatureCrypto.verifies(.web(candidate)) else{throw P.Failure.invalid}
        let body=try JSONEncoder().encode(Complete(signature:signature))
        let data=try await send("POST","/\(pathID(proof.receiptId))/complete",body:body)
        guard case .web(let receipt)=try P.decodeEvidence(data),try receipt.proof.canonical()==proof.canonical(),
              receipt.signature==signature,receipt.revokedAt==nil,SpyderSignatureCrypto.verifies(.web(receipt)) else{throw P.Failure.invalid}
        return receipt
    }
    func revoke(_ receipt:P.Receipt,expected:P.Context) async throws{
        guard receipt.valid,receipt.proof.handle==expected.handle,receipt.revokedAt==nil else{throw P.Failure.invalid}
        _=try await send("DELETE","/\(pathID(receipt.id))",status:204)
    }
    func requests(expected:P.Context) async throws->[P.SigningRequest]{
        let data=try await send("GET","/requests")
        let values=try P.decodeRequests(data)
        guard expected.valid,values.count<=256,Set(values.map(\.id)).count==values.count,
              values.allSatisfy({$0.valid && ($0.sender==expected.handle || $0.recipient==expected.handle)}) else{throw P.Failure.invalid}
        return values
    }
    private struct RequestInput:Encodable{let recipient:String;let label:String;let digest:String;let bytes:Int64}
    func createRequest(recipient:String,label:String,fingerprint:P.Fingerprint,expected:P.Context) async throws->P.SigningRequest{
        guard expected.valid,P.label(label)==label,SpyderSpacePolicy.handle(recipient),recipient != expected.handle,fingerprint.valid else{throw P.Failure.invalid}
        let body=try JSONEncoder().encode(RequestInput(recipient:recipient,label:label,digest:fingerprint.digest,bytes:fingerprint.bytes))
        let data=try await send("POST","/requests",body:body,status:201)
        let value=try P.decodeRequest(data)
        guard value.valid,value.sender==expected.handle,value.recipient==recipient,value.label==label,value.fingerprint==fingerprint,value.state == .pending else{throw P.Failure.invalid}
        return value
    }
    func closeRequest(_ request:P.SigningRequest,expected:P.Context) async throws{
        guard request.valid,request.state == .pending,request.sender==expected.handle || request.recipient==expected.handle else{throw P.Failure.invalid}
        _=try await send("DELETE","/requests/\(pathID(request.id))",status:204)
    }
}

/// Public receipt verification works independently of the native grant gate.
/// Fetch only a validated opaque ID from the canonical origin.
@MainActor final class SpyderSignaturePublicReader{
    typealias P=SpyderSignaturePolicy
    private let session=URLSession(configuration:SpyderSignatureService.configuration())
    private let redirects=SignatureNoRedirects()
    deinit{session.invalidateAndCancel()}
    func cancel(){session.invalidateAndCancel()}
    func receipt(_ id:String,current:()->Bool) async throws->P.Receipt{
        guard P.id(id),current(),let url=URL(string:P.origin+"/v1/public/signatures/"+id) else{throw P.Failure.invalid}
        var request=URLRequest(url:url);request.setValue("application/json",forHTTPHeaderField:"Accept");request.setValue("no-store",forHTTPHeaderField:"Cache-Control")
        let (stream,raw)=try await session.bytes(for:request,delegate:redirects)
        guard current(),let response=raw as? HTTPURLResponse,response.url==url,response.statusCode==200,response.mimeType=="application/json",
              SpyderSignatureService.noStore(response),response.expectedContentLength<=Int64(P.maxReceiptBytes) else{throw P.Failure.unavailable}
        var data=Data()
        for try await byte in stream{try Task.checkCancellation();guard data.count<P.maxReceiptBytes else{throw P.Failure.limit};data.append(byte)}
        guard current(),!Task.isCancelled,case .web(let receipt)=try P.decodeEvidence(data),receipt.id==id,
              SpyderSignatureCrypto.verifies(.web(receipt)) else{throw P.Failure.invalid}
        return receipt
    }
}
#endif
