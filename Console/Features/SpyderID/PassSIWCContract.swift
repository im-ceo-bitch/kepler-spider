import Foundation

/// Public mobile OAuth client configuration. Never contains a client secret or gateway token.
struct PassSIWCConfiguration: Equatable, Sendable {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    let clientID: String
    let redirect: URL
    init(clientID: String, redirect: String) throws {
        guard clientID.range(of: "^oaiapp_[A-Za-z0-9_-]{1,160}$", options: .regularExpression) != nil,
              let c = URLComponents(string: redirect), c.scheme == "https", let host = c.host,
              host.contains("."), host != "localhost", c.port == nil, c.user == nil, c.password == nil,
              c.query == nil, c.fragment == nil, !c.path.isEmpty, c.path != "/", let url = c.url else {
            throw PassChatGPTError(code: "SIWC_NOT_CONFIGURED")
        }
        self.clientID = clientID; self.redirect = url
    }
    static func bundled() throws -> Self {
        try Self(clientID: Bundle.main.object(forInfoDictionaryKey: "PassSIWCClientID") as? String ?? "",
                 redirect: Bundle.main.object(forInfoDictionaryKey: "PassSIWCRedirectURI") as? String ?? "")
    }
    func authorizationURL(state: String, nonce: String, challenge: String, hostID: String) throws -> URL {
        var c = URLComponents(); c.scheme = "https"; c.host = "auth.openai.com"; c.path = "/api/accounts/authorize"
        c.queryItems = ["client_id":clientID,"redirect_uri":redirect.absoluteString,"response_type":"code","scope":Self.scope,"resource":Self.resource,"state":state,"nonce":nonce,"code_challenge":challenge,"code_challenge_method":"S256","ext_agent_host_id":hostID].sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = c.url else { throw PassChatGPTError(code:"INVALID_ACTION") }; return url
    }
    func code(from callback: URL, state: String) throws -> String {
        guard let a = URLComponents(url: callback, resolvingAgainstBaseURL: false), let b = URLComponents(url: redirect, resolvingAgainstBaseURL: false),
              a.scheme == b.scheme, a.host == b.host, a.port == b.port, a.percentEncodedPath == b.percentEncodedPath,
              a.fragment == nil, a.user == nil, a.password == nil, let items = a.queryItems else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        func one(_ key:String) -> String? { let matches = items.filter { $0.name == key }; return matches.count == 1 ? matches[0].value : nil }
        guard !state.isEmpty, one("state") == state, Set(items.map(\.name)).count == items.count else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if items.contains(where: {$0.name == "error"}) { throw PassChatGPTError(code:"AUTH_CANCELLED") }
        if let issuer = one("iss"), issuer != Self.issuer { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if let client = one("client_id"), client != clientID { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        guard let code = one("code"), !code.isEmpty, code.utf8.count <= 8192, !code.unicodeScalars.contains(where: {CharacterSet.controlCharacters.contains($0)}) else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        return code
    }
    static func hasPlanScope(_ scope: String) -> Bool {
        let values = Set(scope.split(whereSeparator: \.isWhitespace).map(String.init))
        return ["resource.invoke","chatgpt.tokens.use.direct","offline_access"].allSatisfy { values.contains($0) }
    }
    static func form(_ values: [String:String]) -> Data {
        let safe = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(values.sorted {$0.key < $1.key}.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters:safe) ?? "") }.joined(separator:"&").utf8)
    }
    static func base64URL(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }
    static func decodeBase64(_ value: String) -> Data? {
        guard !value.isEmpty, value.range(of:"^[A-Za-z0-9_-]+$",options:.regularExpression) != nil, value.count % 4 != 1 else { return nil }
        return Data(base64Encoded:value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/") + String(repeating:"=",count:(4-value.count%4)%4))
    }
    static func models(_ data: Data) throws -> [String] {
        struct Catalog: Decodable { struct Model: Decodable { let slug: String; let visibility: String }; let models:[Model] }
        let decoded = try JSONDecoder().decode(Catalog.self,from:data)
        var seen = Set<String>()
        return Array(decoded.models.filter {$0.visibility == "list"}.map {"openai/" + $0.slug}.filter {PassChatGPTStatus.validModel($0) && seen.insert($0).inserted}.prefix(80))
    }
    static func rsaPKCS1(modulus: Data, exponent: Data) -> Data? {
        func length(_ n:Int) -> Data { if n < 128 {return Data([UInt8(n)])}; var x=n; var b=[UInt8](); while x>0 {b.insert(UInt8(x&255),at:0);x >>= 8};return Data([0x80|UInt8(b.count)]+b) }
        func integer(_ data:Data)->Data { var b=Array(data.drop(while:{$0==0})); if b.isEmpty {b=[0]}; if b[0]&0x80 != 0 {b.insert(0,at:0)}; return Data([2])+length(b.count)+Data(b) }
        let m=Array(modulus.drop(while:{$0==0})); let e=Array(exponent.drop(while:{$0==0})); guard (256...1024).contains(m.count), m.count>256 || m[0]&0x80 != 0, (1...4).contains(e.count) else {return nil}
        let exp=e.reduce(UInt64(0)) {($0<<8)|UInt64($1)}; guard exp>=3, exp<=2147483647, exp%2==1 else{return nil}
        let body=integer(Data(m))+integer(Data(e));return Data([0x30])+length(body.count)+body
    }
}

/// Consumes actual Responses SSE events; a truncated response is never a valid vault command.
struct PassSIWCResponseParser {
    private(set) var text = ""
    private(set) var completed = false
    private var lines: [String] = []
    private var bytes = 0
    mutating func line(_ line: String) throws {
        bytes += line.utf8.count + 1; guard bytes <= 2_000_000 else {throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")}
        if line.isEmpty { try flush(); return }
        if line.hasPrefix("data:") { let value = line.dropFirst(5); lines.append(String(value.first == " " ? value.dropFirst() : value)) }
    }
    private mutating func flush() throws {
        guard !lines.isEmpty else {return}; let data=lines.joined(separator:"\n"); lines=[]
        if data == "[DONE]" {return}
        guard !completed, let event=try JSONSerialization.jsonObject(with:Data(data.utf8)) as? [String:Any], let type=event["type"] as? String else {throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")}
        switch type {
        case "response.output_text.delta":
            guard let delta=event["delta"] as? String, text.utf8.count+delta.utf8.count<=64_000 else {throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")};text += delta
        case "response.completed":
            guard let response=event["response"] as? [String:Any], response["status"] as? String == "completed" else {throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")}; completed=true
        case "response.failed", "response.incomplete", "error":
            let response=event["response"] as? [String:Any]; let error=response?["error"] as? [String:Any]; let code=(error?["code"] as? String) ?? (event["code"] as? String) ?? ""
            throw PassChatGPTError(code:code.contains("usage_limit") || code.contains("rate_limit") ? "USAGE_LIMIT" : "INVALID_MODEL_RESPONSE")
        default: break
        }
    }
    mutating func finish() throws -> String {try flush();guard completed,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw PassChatGPTError(code:"INVALID_MODEL_RESPONSE")};return text}
}
