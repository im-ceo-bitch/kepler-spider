import Foundation
@main struct Test {
    static func main() throws {
        var n=0
        func check(_ value:Bool,_ msg:String) {precondition(value,msg);n+=1}
        let config=try PassSIWCConfiguration(clientID:"oaiapp_fixture",redirect:"https://wallet.example.org/auth/callback")
        let auth=try config.authorizationURL(state:"state",nonce:"nonce",challenge:"challenge",hostID:"urn:uuid:123")
        let c=URLComponents(url:auth,resolvingAgainstBaseURL:false)!
        check(c.host=="auth.openai.com","official host");check(c.path=="/api/accounts/authorize","official path")
        let q=Dictionary(uniqueKeysWithValues:c.queryItems!.map{($0.name,$0.value!)})
        check(q["client_id"]=="oaiapp_fixture","client");check(q["redirect_uri"]==config.redirect.absoluteString,"redirect");check(q["code_challenge_method"]=="S256","pkce");check(q["state"]=="state" && q["nonce"]=="nonce","state and nonce");check(q["resource"]==PassSIWCConfiguration.resource,"resource");check(PassSIWCConfiguration.hasPlanScope(q["scope"]!),"scope")
        for bad in ["","dynamic_agent_client","sk-test"] {check((try? PassSIWCConfiguration(clientID:bad,redirect:config.redirect.absoluteString))==nil,"invalid client")}
        for bad in ["http://wallet.example.org/cb","https://user@wallet.example.org/cb","https://wallet.example.org/cb?x=1","https://wallet.example.org/cb#f","https://localhost/cb","https://wallet.example.org:8443/cb"] {check((try? PassSIWCConfiguration(clientID:config.clientID,redirect:bad))==nil,"unsafe redirect")}
        let base=config.redirect.absoluteString
        let valid=try config.code(from:URL(string:base+"?code=abc%2B123&state=state")!,state:"state");check(valid=="abc+123","callback")
        for bad in [base+"?code=abc&state=bad",base+"?code=abc&code=def&state=state",base+"?state=state&error=access_denied",base+"?code=abc&state=state&client_id=evil",base+"?code=abc&state=state&iss=https://evil.example",base+"?code=abc&state=state#x","https://evil.example/auth/callback?code=abc&state=state","https://wallet.example.org/other?code=abc&state=state"] {check((try? config.code(from:URL(string:bad)!,state:"state"))==nil,"callback rejected")}
        check(!PassSIWCConfiguration.hasPlanScope("openid profile email"),"identity not inference")
        check(String(data:PassSIWCConfiguration.form(["code":"a+b c&d"]),encoding:.utf8)=="code=a%2Bb%20c%26d","form escaping")
        let modelData=Data(#"{"models":[{"slug":"gpt-test","visibility":"list"},{"slug":"hidden","visibility":"hidden"},{"slug":"../bad","visibility":"list"},{"slug":"gpt-test","visibility":"list"}]}"#.utf8)
        let models=try PassSIWCConfiguration.models(modelData);check(models==["openai/gpt-test"],"catalog")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:256),exponent:Data([1,0,1]))?.first==0x30,"DER")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:128),exponent:Data([1,0,1]))==nil,"short RSA")
        check(PassSIWCConfiguration.rsaPKCS1(modulus:Data(repeating:0x80,count:256),exponent:Data([4]))==nil,"even exponent")
        func stream(_ events:[String]) throws -> String {var p=PassSIWCResponseParser();for e in events {try p.line("data: "+e);try p.line("")};return try p.finish()}
        let delta=#"{"type":"response.output_text.delta","delta":"hello"}"#, end=#"{"type":"response.completed","response":{"status":"completed"}}"#
        check((try? stream([delta,end]))=="hello","completed stream")
        check((try? stream([delta]))==nil,"truncated stream")
        check((try? stream([delta,#"{"type":"response.failed"}"#]))==nil,"failed stream")
        check((try? stream([delta,#"{"type":"response.incomplete"}"#]))==nil,"incomplete stream")
        check((try? stream([delta,end,delta]))==nil,"late delta")
        check((try? stream([end]))==nil,"empty reply")
        check((try? stream([delta,#"{"type":"response.completed","response":{"status":"failed"}}"#]))==nil,"failed status")
        let dynamic=try PassSIWCConfiguration.loopback(port:43210)
        let url=try dynamic.authorizationURL(state:"state",nonce:"nonce",challenge:"challenge",hostID:"urn:uuid:123")
        let dynamicQ=Dictionary(uniqueKeysWithValues:URLComponents(url:url,resolvingAgainstBaseURL:false)!.queryItems!.map{($0.name,$0.value!)})
        check(dynamicQ["client_id"]=="dynamic_agent_client","dynamic first sign in")
        check(dynamicQ["agent_name_hint"]=="Spyder Pass","own app identity")
        check(dynamicQ["redirect_uri"]=="http://127.0.0.1:43210/auth/callback","loopback exact")
        let good=dynamic.redirect.absoluteString+"?code=abc%2B123&state=state&client_id=oaiapp_fixture"
        let registration=try dynamic.registration(from:URL(string:good)!,state:"state")
        check(registration.code=="abc+123" && registration.clientID=="oaiapp_fixture","issued client exchange")
        for bad in ["?code=abc&state=state","?code=abc&state=state&client_id=dynamic_agent_client","?code=abc&state=wrong&client_id=oaiapp_fixture","?code=abc&state=state&client_id=oaiapp_a&client_id=oaiapp_b"] {check((try? dynamic.registration(from:URL(string:dynamic.redirect.absoluteString+bad)!,state:"state"))==nil,"reject invalid registration")}
        let returning=try PassSIWCConfiguration.loopback(port:43211,clientID:registration.clientID)
        let returningURL=try returning.authorizationURL(state:"new",nonce:"n",challenge:"c",hostID:"urn:uuid:123",idTokenHint:"hint")
        let returningQ=Dictionary(uniqueKeysWithValues:URLComponents(url:returningURL,resolvingAgainstBaseURL:false)!.queryItems!.map{($0.name,$0.value!)})
        check(returningQ["client_id"]=="oaiapp_fixture" && returningQ["agent_name_hint"]==nil && returningQ["id_token_hint"]=="hint","returning client")
        check((try? returning.registration(from:URL(string:returning.redirect.absoluteString+"?code=abc&state=new&client_id=oaiapp_wrong")!,state:"new"))==nil,"reject substituted issued ID")
        let request="GET /auth/callback?code=abc%2B123&state=state&client_id=oaiapp_fixture HTTP/1.1\r\nHost: 127.0.0.1:43210\r\n\r\n"
        let parsed=try dynamic.httpCallback(Data(request.utf8))
        check(parsed.absoluteString==good,"HTTP callback")
        for bad in [request.replacingOccurrences(of:"GET",with:"POST"),request.replacingOccurrences(of:"43210",with:"43211"),request.replacingOccurrences(of:"/auth/callback?",with:"/other?"),request+"body",request.replacingOccurrences(of:"Host:",with:"X-Host:"),request.replacingOccurrences(of:"127.0.0.1",with:"localhost")] {check((try? dynamic.httpCallback(Data(bad.utf8)))==nil,"reject invalid HTTP callback")}
        for bad in ["http://localhost:43210/auth/callback","http://0.0.0.0:43210/auth/callback","http://127.0.0.1:43210/other","https://example.com/auth/callback"] {check((try? PassSIWCConfiguration(clientID:PassSIWCConfiguration.dynamicClient,redirect:bad))==nil,"reject unsafe dynamic redirect")}
        print("PASS \(n) mobile SIWC contract scenarios")
    }
}
