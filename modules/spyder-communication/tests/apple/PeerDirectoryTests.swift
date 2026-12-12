import Foundation

private actor Mirror {
    let payload: Data
    var calls: [String] = []
    init(_ payload: Data) { self.payload = payload }
    func fetch(_ url: URL, _ limit: Int) throws -> Data {
        precondition(limit == 16 * 1024)
        precondition(url.path.hasPrefix("/v1/messenger/devices/"))
        calls.append(url.host ?? "")
        if url.host == "first.example" { return Data("{}".utf8) }
        return payload
    }
}
@main struct PeerDirectoryTests {
    @MainActor static func main() async throws {
        let id = String(repeating:"a",count:64)
        let b: [String:Any] = ["chain_id":"fixture", "genesis_hash":id, "identity_id":id, "device_key":id, "transport_public_key":id, "signal_identity":"05"+id, "issued_ms":1, "expires_ms":2, "suite":"fixture"]
        let signed: [String:Any] = ["binding":b,"signature":String(repeating:"b",count:128)]
        let good: [String:Any] = ["version":1,"signed":signed,"addresses":["/ip4/127.0.0.1/udp/1234/quic-v1"]]
        func encode(_ o: [String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:o) }
        let bytes = try encode(good)
        let plan = try SpyderPeerDirectory.decode(bytes,identity:id)
        precondition(plan.addresses.count == 1)
        var relayOnly = good; relayOnly["addresses"] = [] as [String]
        let relayPlan = try SpyderPeerDirectory.decode(JSONSerialization.data(withJSONObject: relayOnly), identity: id)
        precondition(relayPlan.addresses.isEmpty)
        var rejected=0
        for field: (String,Any) in [("version",true),("version",2),("addresses",["/a","/a"]),("addresses",["http://example.org"]),("prekey", "no"),("signed",["binding":b,"signature":"bad"])] {
            var bad=good;bad[field.0]=field.1
            do { _ = try SpyderPeerDirectory.decode(encode(bad),identity:id);preconditionFailure("invalid profile accepted") } catch { rejected += 1 }
        }
        do { _ = try SpyderPeerDirectory.decode(bytes,identity:String(repeating:"c",count:64));preconditionFailure() } catch { rejected += 1 }
        do { _ = try SpyderPeerDirectory.decode(Data(repeating:32,count:16385),identity:id);preconditionFailure() } catch { rejected += 1 }
        let a=URL(string:"https://first.example")!, c=URL(string:"https://second.example")!
        let mirror=Mirror(bytes)
        let dir=try SpyderPeerDirectory(origins:[a,c],fetch:{try await mirror.fetch($0,$1)})
        let result=try await dir.lookup(name:"alex.spyder",identity:id);precondition(result.addresses == plan.addresses)
        let calls=await mirror.calls;precondition(calls == ["first.example","second.example"])
        let third=URL(string:"https://third.example")!
        let lazyMirror=Mirror(bytes)
        let lazyDir=try SpyderPeerDirectory(origins:[c,third],fetch:{try await lazyMirror.fetch($0,$1)})
        let first=try await lazyDir.lookup(name:"alex.spyder",identity:id)
        let beforeFallback=await lazyMirror.calls;precondition(beforeFallback == ["second.example"])
        guard let next=first.nextMirror else {preconditionFailure("missing mirror continuation")}
        let last=try await next();precondition(last.nextMirror == nil)
        let afterFallback=await lazyMirror.calls;precondition(afterFallback == ["second.example","third.example"])
        for origins in [[a,a],[URL(string:"http://example.org")!],[URL(string:"https://user@example.org")!],[URL(string:"https://example.org/path")!]] {
            do { _ = try SpyderPeerDirectory(origins:origins);preconditionFailure() } catch { rejected += 1 }
        }
        var n=0
        try await SpyderPrekeyWait.untilReady(attempts:3,interval:.zero){n+=1;return n==2 ? "ready":"pending"};precondition(n==2)
        do {try await SpyderPrekeyWait.untilReady(attempts:2,interval:.zero){"pending"};preconditionFailure()} catch {rejected += 1}
        do {try await SpyderPrekeyWait.untilReady(attempts:2,interval:.zero){"rejected"};preconditionFailure()} catch {rejected += 1}
        let cancelled=Task { @MainActor in try await SpyderPrekeyWait.untilReady(attempts:3,interval:.seconds(1)){"pending"} }
        cancelled.cancel();do {try await cancelled.value;preconditionFailure()} catch is CancellationError {rejected += 1}
        print("PASS peer directory and prekey wait: \(rejected) rejected scenarios, mirror failover and ready transition (test HTTP/native only)")
    }
}
