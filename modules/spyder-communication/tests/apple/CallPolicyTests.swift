import Foundation
@main struct CallPolicyTests {
    static func rejects(_ f: () throws -> Void) { do { try f(); fatalError("expected rejection") } catch {} }
    static func main() throws {
        rejects { _ = try SpyderCallPolicy(privacy: .relayOnly, servers: []) }
        rejects { _ = try SpyderCallPolicy(privacy: .relayOnly, servers: [.init(urls:["stun:example.test"])]) }
        rejects { _ = try SpyderCallPolicy(privacy: .standard, servers: [.init(urls:["turn:example.test"])]) }
        rejects { _ = try SpyderCallPolicy(privacy: .standard, servers: [.init(urls:["https:example.test"])]) }
        let relay = try SpyderCallPolicy(privacy: .relayOnly, servers: [.init(urls:["turns:example.test:5349"],username:"short-lived",credential:"fixture")])
        let safe = "candidate:1 1 udp 1 192.0.2.10 5000 typ relay raddr 0.0.0.0 rport 0"
        try relay.validateLocalCandidate(safe)
        rejects { try relay.validateLocalCandidate("candidate:1 1 udp 1 10.0.0.1 5000 typ host") }
        rejects { try relay.validateLocalCandidate(safe.replacingOccurrences(of: "0.0.0.0", with: "10.0.0.1")) }
        try relay.validateLocalSDP("v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\nc=IN IP4 0.0.0.0\r\na=\(safe)\r\n")
        rejects { try relay.validateLocalSDP("v=0\r\nc=IN IP4 10.0.0.1\r\n") }
        rejects { try relay.validateLocalSDP("a=candidate:1 1 udp 1 10.0.0.1 5000 typ host\r\n") }
        let standard = try SpyderCallPolicy(privacy: .standard, servers: [])
        try standard.validateLocalCandidate("candidate:1 1 udp 1 10.0.0.1 5000 typ host")
        print("Call policy: 10 scenarios passed")
    }
}
