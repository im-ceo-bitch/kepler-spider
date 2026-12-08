import Foundation
import SwiftUI
import AuthenticationServices
import Security
import CryptoKit
import UIKit

private final class PassSIWCNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor final class PassSIWCBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var anchor: ASPresentationAnchor?
    private var attempt: UUID?
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor ?? ASPresentationAnchor() }
    private func finish(_ result: Result<URL,Error>, id: UUID?) {
        guard let id, attempt == id, let c = continuation else {return}
        continuation=nil;attempt=nil;session=nil;anchor=nil;c.resume(with:result)
    }
    func cancel() {let old=session;finish(.failure(CancellationError()),id:attempt);old?.cancel()}
    func open(_ url:URL, redirect:URL) async throws -> URL {
        guard #available(iOS 17.4, macCatalyst 17.4, *) else {throw PassChatGPTError(code:"SIWC_OS_REQUIRED")}
        guard session == nil, let host=redirect.host,
              let window=UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).filter({$0.activationState == .foregroundActive}).flatMap({$0.windows}).first(where:{$0.isKeyWindow}) else {throw PassChatGPTError(code:"AUTH_BROWSER_UNAVAILABLE")}
        let id=UUID();attempt=id;anchor=window
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (c:CheckedContinuation<URL,Error>) in
                continuation=c
                let browser=ASWebAuthenticationSession(url:url, callback:.https(host:host,path:redirect.path)) { [weak self] callback,error in
                    Task { @MainActor in
                        if let callback {self?.finish(.success(callback),id:id)}
                        else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {self?.finish(.failure(PassChatGPTError(code:"AUTH_CANCELLED")),id:id)}
                        else {self?.finish(.failure(error ?? PassChatGPTError(code:"AUTH_CANCELLED")),id:id)}
                    }
                }
                browser.presentationContextProvider=self;browser.prefersEphemeralWebBrowserSession=false;session=browser
                if !browser.start() {finish(.failure(PassChatGPTError(code:"AUTH_BROWSER_UNAVAILABLE")),id:id)}
            }
        },onCancel:{Task { @MainActor [weak self] in if self?.attempt == id {self?.cancel()} }})
    }
}

private struct PassSIWCCredential: Codable, Sendable {
    let clientID:String; let redirect:String; let subject:String; let email:String?
    let access:String; let refresh:String; let scope:String; let expiry:Date
}
private struct PassSIWCTokens: Decodable {
    let access_token:String; let refresh_token:String?; let id_token:String?; let token_type:String; let expires_in:Double; let scope:String?
}
private enum PassSIWCKeychain {
    static let query:[String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.spyder.wallet.pass.siwc.v1",kSecAttrAccount as String:"account"]
    static func read() -> PassSIWCCredential? {
        var q=query;q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne;var out:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&out)==errSecSuccess,let data=out as? Data,data.count<=128_000 else{return nil}
        return try? JSONDecoder().decode(PassSIWCCredential.self,from:data)
    }
    static func save(_ value:PassSIWCCredential) throws {
        let data=try JSONEncoder().encode(value);guard data.count<=128_000 else {throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}
        let attributes:[String:Any]=[kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result=SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if result==errSecItemNotFound {var q=query;attributes.forEach {q[$0.key]=$0.value};guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else{throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}}
        else if result != errSecSuccess {throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}
    }
    static func remove() throws {let result=SecItemDelete(query as CFDictionary);guard result==errSecSuccess || result==errSecItemNotFound else{throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}}
}

/// Single mobile account. Tokens never enter the vault, bridge, chat history or diagnostics.
@MainActor final class PassSIWCAccount {
    static let shared=PassSIWCAccount()
    static let selectionKey="spyder.pass.chatgpt.route.v1"
    private let browser=PassSIWCBrowser()
    private let session:URLSession
    private var models:[String]=[]
    private var verifiedModel:String?
    private var verifiedSubject:String?
    private var generation=UUID()
    private var refreshJob:Task<PassSIWCCredential,Error>?
    private var signingIn=false
    private var forceRefresh=false
    private init(){let c=URLSessionConfiguration.ephemeral;c.urlCache=nil;c.httpCookieStorage=nil;c.httpShouldSetCookies=false;c.urlCredentialStorage=nil;c.requestCachePolicy = .reloadIgnoringLocalCacheData;c.timeoutIntervalForRequest=45;c.timeoutIntervalForResource=120;session=URLSession(configuration:c,delegate:PassSIWCNoRedirect(),delegateQueue:nil)}
    private func credential() -> PassSIWCCredential? {
        guard let config=try? PassSIWCConfiguration.bundled(),let value=PassSIWCKeychain.read(),value.clientID==config.clientID,value.redirect==config.redirect.absoluteString,PassSIWCConfiguration.hasPlanScope(value.scope) else{return nil};return value
    }
    var connected:Bool {credential() != nil}
    var email:String? {credential()?.email}
    func cancelLogin(){browser.cancel()}
    private func random() throws -> String {var b=[UInt8](repeating:0,count:32);let status=b.withUnsafeMutableBytes{SecRandomCopyBytes(kSecRandomDefault,$0.count,$0.baseAddress!)};guard status==errSecSuccess else{throw PassChatGPTError(code:"AUTH_RANDOM_FAILURE")};return PassSIWCConfiguration.base64URL(Data(b))}
    private func hostID()->String {let key="spyder.pass.siwc.host.v1";if let saved=UserDefaults.standard.string(forKey:key),saved.hasPrefix("urn:uuid:"),UUID(uuidString:String(saved.dropFirst(9))) != nil{return saved};let value="urn:uuid:"+UUID().uuidString.lowercased();UserDefaults.standard.set(value,forKey:key);return value}
    private func checkedData(_ request:URLRequest, limit:Int=256_000) async throws -> Data {
        let (bytes,response)=try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse else{throw PassChatGPTError(code:"NETWORK_FAILURE")}
        guard http.statusCode==200 else{throw PassChatGPTError(code:http.statusCode==401 ? "AUTH_EXPIRED" : http.statusCode==429 ? "USAGE_LIMIT" : http.statusCode==403 ? "PLAN_ACCESS_DENIED" : "OAUTH_REQUEST_FAILED")}
        guard response.expectedContentLength<=Int64(limit) else{throw PassChatGPTError(code:"OAUTH_REQUEST_FAILED")};var data=Data();for try await byte in bytes {guard data.count<limit else{throw PassChatGPTError(code:"OAUTH_REQUEST_FAILED")};data.append(byte)};return data
    }
    private func exchange(_ form:[String:String]) async throws -> PassSIWCTokens {
        var req=URLRequest(url:URL(string:"https://auth.openai.com/api/accounts/oauth/token")!);req.httpMethod="POST";req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type");req.setValue("application/json",forHTTPHeaderField:"Accept");req.httpBody=PassSIWCConfiguration.form(form)
        let result=try JSONDecoder().decode(PassSIWCTokens.self,from:try await checkedData(req))
        guard result.token_type.lowercased()=="bearer",!result.access_token.isEmpty,result.access_token.utf8.count<=64_000,result.expires_in.isFinite,result.expires_in>0,result.expires_in<=31_536_000 else{throw PassChatGPTError(code:"INVALID_TOKEN")};return result
    }
    private func verifyIdentity(_ token:String, config:PassSIWCConfiguration, nonce:String) async throws -> (String,String?) {
        let parts=token.split(separator:".",omittingEmptySubsequences:false).map(String.init)
        guard token.utf8.count<=64_000,parts.count==3,let hd=PassSIWCConfiguration.decodeBase64(parts[0]),let pd=PassSIWCConfiguration.decodeBase64(parts[1]),let sig=PassSIWCConfiguration.decodeBase64(parts[2]),let header=try JSONSerialization.jsonObject(with:hd) as? [String:Any],header["alg"] as? String=="RS256",let kid=header["kid"] as? String,!kid.isEmpty,let claims=try JSONSerialization.jsonObject(with:pd) as? [String:Any] else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let data=try await checkedData(URLRequest(url:URL(string:"https://auth.openai.com/.well-known/jwks.json")!))
        guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],let keys=obj["keys"] as? [[String:Any]] else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let matches=keys.filter{($0["kid"] as? String)==kid}
        guard matches.count==1,let jwk=matches.first,jwk["kty"] as? String=="RSA",(jwk["alg"] as? String ?? "RS256")=="RS256",(jwk["use"] as? String ?? "sig")=="sig",(jwk["key_ops"] as? [String] ?? ["verify"]).contains("verify"),let n=jwk["n"] as? String,let e=jwk["e"] as? String,let modulus=PassSIWCConfiguration.decodeBase64(n),let exponent=PassSIWCConfiguration.decodeBase64(e),let der=PassSIWCConfiguration.rsaPKCS1(modulus:modulus,exponent:exponent) else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let attrs:[String:Any]=[kSecAttrKeyType as String:kSecAttrKeyTypeRSA,kSecAttrKeyClass as String:kSecAttrKeyClassPublic];guard let key=SecKeyCreateWithData(der as CFData,attrs as CFDictionary,nil),SecKeyVerifySignature(key,.rsaSignatureMessagePKCS1v15SHA256,Data((parts[0]+"."+parts[1]).utf8) as CFData,sig as CFData,nil) else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let now=Date().timeIntervalSince1970;let audiences=(claims["aud"] as? [String]) ?? (claims["aud"] as? String).map{[$0]} ?? []
        guard claims["iss"] as? String==PassSIWCConfiguration.issuer,audiences.contains(config.clientID),audiences.count==1 || claims["azp"] as? String==config.clientID,claims["nonce"] as? String==nonce,let exp=claims["exp"] as? Double,exp.isFinite,exp>now-5,let iat=claims["iat"] as? Double,iat.isFinite,iat<=now+5,let sub=claims["sub"] as? String,!sub.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        if let nbf=claims["nbf"] as? Double,nbf>now+5 {throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        return (sub,claims["email"] as? String)
    }
    func signIn() async throws -> String {
        guard !signingIn,refreshJob==nil else{throw PassChatGPTError(code:"STATE_BUSY")};signingIn=true;defer{signingIn=false}
        let config=try PassSIWCConfiguration.bundled(),state=try random(),nonce=try random(),verifier=try random()
        let challenge=PassSIWCConfiguration.base64URL(Data(SHA256.hash(data:Data(verifier.utf8))))
        let url=try config.authorizationURL(state:state,nonce:nonce,challenge:challenge,hostID:hostID())
        let callback=try await browser.open(url,redirect:config.redirect);try Task.checkCancellation()
        let code=try config.code(from:callback,state:state)
        let tokens=try await exchange(["grant_type":"authorization_code","client_id":config.clientID,"redirect_uri":config.redirect.absoluteString,"code_verifier":verifier,"code":code,"resource":PassSIWCConfiguration.resource])
        guard let scope=tokens.scope,PassSIWCConfiguration.hasPlanScope(scope),let refresh=tokens.refresh_token,!refresh.isEmpty,let idToken=tokens.id_token else{throw PassChatGPTError(code:"PLAN_ACCESS_DENIED")}
        let (subject,email)=try await verifyIdentity(idToken,config:config,nonce:nonce);try Task.checkCancellation()
        let value=PassSIWCCredential(clientID:config.clientID,redirect:config.redirect.absoluteString,subject:subject,email:email,access:tokens.access_token,refresh:refresh,scope:scope,expiry:Date().addingTimeInterval(tokens.expires_in))
        generation=UUID();verifiedModel=nil;verifiedSubject=nil;models=[];forceRefresh=false;try PassSIWCKeychain.save(value);UserDefaults.standard.set("direct",forKey:Self.selectionKey)
        return try await verify()
    }
    private func fresh() async throws -> PassSIWCCredential {
        guard let old=credential() else{throw PassChatGPTError(code:"AUTH_EXPIRED")};if !forceRefresh && old.expiry.timeIntervalSinceNow>90{return old}
        if let job=refreshJob{return try await job.value}
        let id=generation
        let job=Task { @MainActor () throws -> PassSIWCCredential in
            let t=try await self.exchange(["grant_type":"refresh_token","client_id":old.clientID,"refresh_token":old.refresh,"resource":PassSIWCConfiguration.resource])
            let scope=t.scope ?? old.scope;guard PassSIWCConfiguration.hasPlanScope(scope),self.generation==id else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
            let value=PassSIWCCredential(clientID:old.clientID,redirect:old.redirect,subject:old.subject,email:old.email,access:t.access_token,refresh:t.refresh_token ?? old.refresh,scope:scope,expiry:Date().addingTimeInterval(t.expires_in))
            guard !value.refresh.isEmpty else{throw PassChatGPTError(code:"INVALID_TOKEN")};try PassSIWCKeychain.save(value);self.forceRefresh=false;return value
        };refreshJob=job;defer{if generation==id{refreshJob=nil}};return try await job.value
    }
    private func catalog(_ value:PassSIWCCredential) async throws -> [String] {var req=URLRequest(url:URL(string:"https://api.openai.com/v1/models")!);req.setValue("Bearer "+value.access,forHTTPHeaderField:"Authorization");return try PassSIWCConfiguration.models(try await checkedData(req))}
    private func response(_ prompt:String,model:String,value:PassSIWCCredential) async throws -> String {
        guard PassChatGPTStatus.validModel(model),!prompt.isEmpty,prompt.utf8.count<=PassChatGPTClient.maxPromptBytes else{throw PassChatGPTError(code:"INVALID_ACTION")}
        var req=URLRequest(url:URL(string:"https://api.openai.com/v1/responses")!);req.httpMethod="POST";req.setValue("Bearer "+value.access,forHTTPHeaderField:"Authorization");req.setValue("application/json",forHTTPHeaderField:"Content-Type");req.setValue("text/event-stream",forHTTPHeaderField:"Accept")
        req.httpBody=try JSONSerialization.data(withJSONObject:["model":String(model.dropFirst(7)),"input":[["role":"user","content":prompt]],"store":false,"stream":true])
        let (bytes,res)=try await session.bytes(for:req);guard let http=res as? HTTPURLResponse else{throw PassChatGPTError(code:"NETWORK_FAILURE")}
        guard http.statusCode==200 else{if http.statusCode==401{verifiedModel=nil;forceRefresh=true};throw PassChatGPTError(code:http.statusCode==401 ? "AUTH_EXPIRED" : http.statusCode==429 ? "USAGE_LIMIT" : http.statusCode==403 ? "PLAN_ACCESS_DENIED" : "INVALID_MODEL_RESPONSE")}
        guard http.value(forHTTPHeaderField:"Content-Type")?.lowercased().hasPrefix("text/event-stream")==true else{throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")}
        var parser=PassSIWCResponseParser();var line=Data();var count=0
        for try await byte in bytes {try Task.checkCancellation();count+=1;guard count<=2_000_000 else{throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")};if byte==10 {if line.last==13{line.removeLast()};guard let s=String(data:line,encoding:.utf8) else{throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")};try parser.line(s);line.removeAll(keepingCapacity:true)} else {line.append(byte)}}
        if !line.isEmpty{guard let s=String(data:line,encoding:.utf8) else{throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")};try parser.line(s)}
        return try parser.finish()
    }
    func verify(preferred:String?=nil) async throws -> String {
        let id=generation;let value=try await fresh();let available=try await catalog(value);guard let model=preferred.flatMap({available.contains($0) ? $0:nil}) ?? available.first else{throw PassChatGPTError(code:"MODEL_UNAVAILABLE")}
        _=try await response("Reply with exactly OK.",model:model,value:value);try Task.checkCancellation();guard id==generation,credential()?.subject==value.subject else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
        models=available;verifiedModel=model;verifiedSubject=value.subject;return model
    }
    func status() -> PassChatGPTStatus {
        guard let c=credential() else{return .init(state:"disconnected",code:"DISCONNECTED",models:[])}
        if let model=verifiedModel,verifiedSubject==c.subject,!forceRefresh,c.expiry.timeIntervalSinceNow>90 {return .init(state:"connected",code:"VERIFIED",models:models,model:model)}
        return .init(state:"unknown",code:"TEST_REQUIRED",models:[])
    }
    func ask(model:String,prompt:String,operation:UUID) async throws -> PassChatGPTStatus {
        let id=generation;let value=try await fresh();guard verifiedModel==model,verifiedSubject==value.subject else{throw PassChatGPTError(code:"MODEL_UNAVAILABLE")}
        let reply=try await response(prompt,model:model,value:value);try Task.checkCancellation();guard generation==id else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
        return .init(state:"connected",code:"VERIFIED",models:models,model:model,operation:operation.uuidString.lowercased(),reply:reply)
    }
    func signOut() async throws {
        guard !signingIn else{throw PassChatGPTError(code:"STATE_BUSY")};let pending=refreshJob; if let pending {_ = try? await pending.value}
        let old=credential();generation=UUID();refreshJob=nil;verifiedModel=nil;verifiedSubject=nil;models=[];try PassSIWCKeychain.remove();UserDefaults.standard.set("direct",forKey:Self.selectionKey)
        guard let old else{return}
        // Discover the official revocation endpoint. Do not send a token to an arbitrary host.
        do {let data=try await checkedData(URLRequest(url:URL(string:"https://auth.openai.com/.well-known/openid-configuration")!));guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],obj["issuer"] as? String==PassSIWCConfiguration.issuer,let raw=obj["revocation_endpoint"] as? String,let c=URLComponents(string:raw),c.scheme=="https",c.host=="auth.openai.com",c.user==nil,c.password==nil,c.port==nil,c.query==nil,c.fragment==nil,let url=c.url else{throw PassChatGPTError(code:"REVOCATION_UNCONFIRMED")};var req=URLRequest(url:url);req.httpMethod="POST";req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type");req.httpBody=PassSIWCConfiguration.form(["token":old.refresh,"token_type_hint":"refresh_token","client_id":old.clientID]);_=try await checkedData(req)} catch {throw PassChatGPTError(code:"REVOCATION_UNCONFIRMED")}
    }
}

/// Reuses the existing chat protocol and all local vault privacy gates. No new AI engine.
@MainActor enum PassChatGPTRoute {
    case direct, bridge(PassChatGPTClient)
    static func current()->Self? {
        let choice=UserDefaults.standard.string(forKey:PassSIWCAccount.selectionKey)
        if choice != "bridge", PassSIWCAccount.shared.connected {return .direct}
        if choice=="direct" {return nil}
        if let pair=PassChatGPTKeychain.read(){return .bridge(PassChatGPTClient(connection:pair))};return nil
    }
    func request(_ action:PassChatGPTAction,model:String?=nil,operation:UUID?=nil) async throws -> PassChatGPTStatus {
        switch self {case .bridge(let client):return try await client.request(action,model:model,operation:operation)
        case .direct:
            let account=PassSIWCAccount.shared
            switch action {case .status,.cancel:return account.status();case .inspect,.test:_=try await account.verify(preferred:model ?? UserDefaults.standard.string(forKey:"spyder.pass.chatgpt.selected.v1"));return account.status();default:throw PassChatGPTError(code:"INVALID_ACTION")}
        }
    }
    func startAsk(model:String,operation:UUID,prompt:String) async throws -> PassChatGPTStatus {switch self{case .bridge(let client):return try await client.startAsk(model:model,operation:operation,prompt:prompt);case .direct:return try await PassSIWCAccount.shared.ask(model:model,prompt:prompt,operation:operation)}}
    func awaitCompletion(_ initial:PassChatGPTStatus,operation:UUID,deadline:ContinuousClock.Instant) async throws -> PassChatGPTStatus {switch self{case .bridge(let client):return try await client.awaitCompletion(initial,operation:operation,deadline:deadline);case .direct:return initial}}
}
