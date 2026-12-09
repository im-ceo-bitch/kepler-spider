import Foundation

/// Public mobile OAuth client configuration. Never contains a client secret or gateway token.
struct PassSIWCConfiguration: Equatable, Sendable {
    static let issuer = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    let clientID: String
    let redirect: URL
    static let dynamicClient = "dynamic_agent_client"
    static func issuedID(_ value: String) -> Bool {
        value.range(of: "^oaiapp_[A-Za-z0-9_-]{1,160}$", options: .regularExpression) != nil
    }
    init(clientID: String, redirect: String) throws {
        guard let c = URLComponents(string: redirect), let host = c.host,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let url = c.url else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        let loopback = c.scheme == "http" && host == "127.0.0.1" && c.path == "/auth/callback" && c.port.map { (1...65535).contains($0) } == true
        let registered = c.scheme == "https" && host.contains(".") && host != "localhost" && c.port == nil && !c.path.isEmpty && c.path != "/"
        guard (loopback && (clientID == Self.dynamicClient || Self.issuedID(clientID))) || (registered && Self.issuedID(clientID)) else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        self.clientID = clientID; self.redirect = url
    }
    static func loopback(port: UInt16, clientID: String = dynamicClient) throws -> Self {
        try Self(clientID:clientID, redirect:"http://127.0.0.1:\(port)/auth/callback")
    }
    func authorizationURL(state: String, nonce: String, challenge: String, hostID: String, idTokenHint: String? = nil) throws -> URL {
        var c = URLComponents(); c.scheme = "https"; c.host = "auth.openai.com"; c.path = "/api/accounts/authorize"
        var query = ["client_id":clientID,"redirect_uri":redirect.absoluteString,"response_type":"code","scope":Self.scope,"resource":Self.resource,"state":state,"nonce":nonce,"code_challenge":challenge,"code_challenge_method":"S256","ext_agent_host_id":hostID]
        if clientID == Self.dynamicClient { query["agent_name_hint"] = "Spyder Pass" }
        else if let idTokenHint { query["id_token_hint"] = idTokenHint }
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        guard let url = c.url else { throw PassChatGPTError(code:"INVALID_ACTION") }; return url
    }
    func registration(from callback: URL, state: String) throws -> (code: String, clientID: String) {
        guard let a = URLComponents(url: callback, resolvingAgainstBaseURL: false), let b = URLComponents(url: redirect, resolvingAgainstBaseURL: false),
              a.scheme == b.scheme, a.host == b.host, a.port == b.port, a.percentEncodedPath == b.percentEncodedPath,
              a.fragment == nil, a.user == nil, a.password == nil, let items = a.queryItems else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        func one(_ key:String) -> String? { let matches = items.filter { $0.name == key }; return matches.count == 1 ? matches[0].value : nil }
        guard !state.isEmpty, one("state") == state, Set(items.map(\.name)).count == items.count else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if let issuer = one("iss"), issuer != Self.issuer { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        if items.contains(where: {$0.name == "error"}) { throw PassChatGPTError(code:"AUTH_CANCELLED") }
        let issued = one("client_id") ?? clientID
        guard Self.issuedID(issued), clientID == Self.dynamicClient || issued == clientID,
              let code = one("code"), !code.isEmpty, code.utf8.count <= 8192, !code.unicodeScalars.contains(where: {CharacterSet.controlCharacters.contains($0)}) else { throw PassChatGPTError(code:"INVALID_CALLBACK") }
        return (code,issued)
    }
    func code(from callback: URL, state: String) throws -> String { try registration(from:callback,state:state).code }
    /// Only accept a browser GET to this attempt's exact loopback callback; no arbitrary proxying.
    func httpCallback(_ data: Data) throws -> URL {
        guard data.count <= 32768, let text=String(data:data,encoding:.utf8), let end=text.range(of:"\r\n\r\n"), end.upperBound == text.endIndex else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        let lines=text[..<end.lowerBound].components(separatedBy:"\r\n")
        let parts=lines.first?.split(separator:" ",omittingEmptySubsequences:false) ?? []
        guard parts.count==3,parts[0]=="GET",parts[2]=="HTTP/1.1" || parts[2]=="HTTP/1.0",parts[1].hasPrefix("/auth/callback?"),let port=redirect.port else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        let hosts=lines.dropFirst().filter{$0.lowercased().hasPrefix("host:")}
        guard hosts.count==1,hosts[0].dropFirst(5).trimmingCharacters(in:.whitespaces)=="127.0.0.1:\(port)",let url=URL(string:"http://127.0.0.1:\(port)"+String(parts[1])),url.fragment==nil else {throw PassChatGPTError(code:"INVALID_CALLBACK")}
        return url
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
    // The account catalog owns eligibility and order. Ignore malformed individual
    // rows, as OpenClaw does, but never invent models or accept a different envelope.
    static func models(_ data: Data) throws -> [String] {
        func invalid(_ reason: String) -> PassChatGPTError {
            PassChatGPTError(code:"INVALID_SERVER_RESPONSE", diagnostic:"MODEL_CATALOG · HTTP 200 · " + reason)
        }
        guard !data.isEmpty else { throw invalid("EMPTY_BODY") }
        guard let json = try? JSONSerialization.jsonObject(with:data) else { throw invalid("INVALID_JSON") }
        guard let root = json as? [String:Any] else { throw invalid("INVALID_ENVELOPE") }
        guard let rows = root["models"] as? [Any] else {
            throw invalid(root["models"] != nil ? "MODELS_NOT_ARRAY" : (root["data"] is [Any] ? "UNEXPECTED_DATA_ENVELOPE" : "MODELS_MISSING"))
        }
        var seen = Set<String>()
        var result = [String]()
        for row in rows {
            guard let record = row as? [String:Any], record["visibility"] as? String == "list",
                  let raw = record["slug"] as? String else { continue }
            let model = "openai/" + raw.trimmingCharacters(in:.whitespacesAndNewlines)
            guard PassChatGPTStatus.validModel(model), seen.insert(model).inserted else { continue }
            result.append(model)
            if result.count == 80 { break }
        }
        return result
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
    private var eventName: String?
    private var bytes = 0
    private var rawBytes = 0
    private var pending = Data()
    private var afterCR = false
    private var firstLine = true

    static func invalid(_ reason: String) -> PassChatGPTError {
        PassChatGPTError(code:"INVALID_MODEL_RESPONSE", diagnostic:"MODEL_RESPONSE · HTTP 200 · " + reason)
    }
    static func validateContentType(_ value: String?) throws {
        let media = value?.split(separator:";",maxSplits:1).first?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        guard media == "text/event-stream" else {
            let reason = media == "application/json" ? "UNEXPECTED_JSON" : media == "text/html" ? "UNEXPECTED_HTML" : media == nil ? "MISSING_CONTENT_TYPE" : "UNEXPECTED_CONTENT_TYPE"
            throw invalid(reason)
        }
    }
    // Parse the actual wire framing, including CRLF, LF, CR and split UTF-8.
    mutating func feed(_ byte: UInt8) throws {
        rawBytes += 1; guard rawBytes <= 2_000_000 else {throw Self.invalid("STREAM_TOO_LARGE")}
        if afterCR {afterCR=false; if byte==10 {return}}
        if byte==13 || byte==10 {
            try consumePending(); afterCR = byte==13
        } else {pending.append(byte)}
    }
    private mutating func consumePending() throws {
        guard let value=String(data:pending,encoding:.utf8) else {throw Self.invalid("INVALID_UTF8")}
        pending.removeAll(keepingCapacity:true)
        try line(value)
    }
    mutating func line(_ raw: String) throws {
        bytes += raw.utf8.count + 1; guard bytes <= 2_000_000 else {throw Self.invalid("STREAM_TOO_LARGE")}
        var line=raw
        if firstLine {firstLine=false; if line.hasPrefix("\u{FEFF}"){line.removeFirst()}}
        if line.isEmpty { try flush(); return }
        if line.hasPrefix(":") {return}
        let fields=line.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
        guard let field=fields.first else{return}
        let rest=fields.count==2 ? fields[1] : ""
        let value=String(rest.first == " " ? rest.dropFirst() : rest)
        if field=="data" {lines.append(value)}
        else if field=="event" {eventName=value}
    }
    private mutating func flush() throws {
        let name=eventName;eventName=nil
        guard !lines.isEmpty else {return}; let data=lines.joined(separator:"\n"); lines=[]
        if data == "[DONE]" {return}
        guard !completed else {throw Self.invalid("EVENT_AFTER_COMPLETION")}
        guard let event=(try? JSONSerialization.jsonObject(with:Data(data.utf8))) as? [String:Any] else {throw Self.invalid("INVALID_EVENT_JSON")}
        guard let type=event["type"] as? String ?? name, !type.isEmpty else {throw Self.invalid("MISSING_EVENT_TYPE")}
        if let name, name != "message", name != type {throw Self.invalid("EVENT_TYPE_MISMATCH")}
        switch type {
        case "response.output_text.delta":
            guard let delta=event["delta"] as? String else {throw Self.invalid("INVALID_TEXT_DELTA")}
            guard text.utf8.count+delta.utf8.count<=64_000 else {throw Self.invalid("TEXT_TOO_LARGE")};text += delta
        case "response.completed":
            guard let response=event["response"] as? [String:Any] else {throw Self.invalid("MISSING_FINAL_RESPONSE")}
            if let status=response["status"], (status as? String) != "completed", !(status is NSNull) {throw Self.invalid("UNEXPECTED_FINAL_STATUS")}
            guard response["error"] == nil || response["error"] is NSNull else {throw Self.invalid("FINAL_RESPONSE_HAS_ERROR")}
            // The terminal event can carry the authoritative text even when no deltas arrived.
            if let output=response["output"] as? [[String:Any]] {
                var final=""
                for item in output where item["type"] as? String == "message" && item["role"] as? String == "assistant" {
                    for part in item["content"] as? [[String:Any]] ?? [] where part["type"] as? String == "output_text" {
                        guard let value=part["text"] as? String else {throw Self.invalid("INVALID_FINAL_TEXT")}
                        guard final.utf8.count+value.utf8.count<=64_000 else {throw Self.invalid("TEXT_TOO_LARGE")};final += value
                    }
                }
                if !final.isEmpty {text=final}
            }
            completed=true
        case "response.failed", "response.incomplete", "error":
            let response=event["response"] as? [String:Any]
            let error=(response?["error"] as? [String:Any]) ?? (event["error"] as? [String:Any])
            let incomplete=response?["incomplete_details"] as? [String:Any]
            let code=(error?["code"] as? String) ?? (event["code"] as? String) ?? (incomplete?["reason"] as? String)
            let local: String
            switch code {
            case "subscription_sharing_usage_limit_exceeded", "rate_limit_exceeded", "usage_limit_reached": local="USAGE_LIMIT"
            case "subscription_sharing_user_not_eligible", "subscription_sharing_route_not_supported", "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context": local="PLAN_ACCESS_DENIED"
            case "subscription_sharing_invalid_user", "token_expired": local="AUTH_EXPIRED"
            default: local="INVALID_MODEL_RESPONSE"
            }
            throw PassChatGPTError(code:local, diagnostic:["MODEL_RESPONSE", "HTTP 200", type=="response.failed" ? "STREAM_FAILED" : type=="response.incomplete" ? "STREAM_INCOMPLETE" : "STREAM_ERROR", PassSIWCDiagnostics.safeCode(code)].compactMap{$0}.joined(separator:" · "))
        default: break
        }
    }
    mutating func finish() throws -> String {
        if !pending.isEmpty {try consumePending()}
        try flush()
        guard completed else {throw Self.invalid("MISSING_COMPLETION")}
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw Self.invalid("EMPTY_OUTPUT_TEXT")}
        return text
    }
}

/// Only structured, bounded error codes are shown. Never display server messages,
/// request bodies, URLs, headers, authorization codes, or token values.
enum PassSIWCDiagnostics {
    enum Stage: String { case tokenExchange = "TOKEN_EXCHANGE", refresh = "TOKEN_REFRESH", identity = "ID_TOKEN", catalog = "MODEL_CATALOG", inference = "MODEL_RESPONSE", registration = "REGISTRATION", revocation = "REVOCATION" }
    static func safeCode(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 64,
              value.range(of: "^[a-zA-Z][a-zA-Z0-9_-]{0,63}$", options: .regularExpression) != nil,
              !["sk-", "eyj", "oaiapp_", "bearer", "ghp_", "github_pat_", "sess-"].contains(where: { value.lowercased().hasPrefix($0) }) else { return nil }
        // Error codes are identifiers, not opaque high-entropy strings. Require words.
        guard value.range(of: "^[A-Za-z]+(?:[_-][A-Za-z]+[0-9]{0,4})*$", options: .regularExpression) != nil else { return nil }
        return value
    }
    static func serverCode(_ data: Data) -> String? {
        guard data.count <= 16_384, let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let nested = object["error"] as? [String: Any]
        return safeCode(nested?["code"] as? String) ?? safeCode(object["error"] as? String) ?? safeCode(nested?["type"] as? String) ?? safeCode(object["code"] as? String)
    }
    static func http(_ stage: Stage, status: Int, body: Data) -> PassChatGPTError {
        let remote = serverCode(body)
        let code: String
        if stage == .refresh && remote == "invalid_grant" { code = "AUTH_EXPIRED" }
        else if stage == .tokenExchange && remote == "invalid_grant" { code = "AUTH_CODE_EXPIRED" }
        else if status == 401 { code = stage == .catalog || stage == .inference || stage == .refresh ? "AUTH_EXPIRED" : "OAUTH_REQUEST_FAILED" }
        else if status == 429 { code = "USAGE_LIMIT" }
        else if status == 403 { code = "PLAN_ACCESS_DENIED" }
        else { code = stage == .inference ? "INVALID_MODEL_RESPONSE" : "OAUTH_REQUEST_FAILED" }
        return PassChatGPTError(code: code, diagnostic: [stage.rawValue, "HTTP \(status)", remote].compactMap { $0 }.joined(separator: " · "))
    }
    static func local(_ stage: Stage, _ error: Error) -> PassChatGPTError {
        if let known = error as? PassChatGPTError { return PassChatGPTError(code: known.code, diagnostic: known.diagnostic ?? stage.rawValue + " · " + known.code) }
        if let network = error as? URLError { return PassChatGPTError(code: "NETWORK_FAILURE", diagnostic: stage.rawValue + " · URLSession \(network.code.rawValue)") }
        return PassChatGPTError(code: "INVALID_SERVER_RESPONSE", diagnostic: stage.rawValue + " · INVALID_SERVER_RESPONSE")
    }
}
