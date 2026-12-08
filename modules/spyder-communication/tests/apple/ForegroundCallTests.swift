import Foundation

private let id = String(repeating: "a", count: 32)
private let identity = String(repeating: "b", count: 64)
private let sdp = "v=0\r\na=fingerprint:sha-256 " + Array(repeating: "AB", count: 32).joined(separator: ":") + "\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
private let ice = SpyderCallICE(candidate: "candidate:1 1 udp 1 192.0.2.1 5000 typ host", mid: "0", mline: 0)
private func notice(_ type: String, generation: UInt32 = 0, extra: [String: Any] = [:]) -> [String: Any] {
    ["type":type,"id":id,"generation":generation,"peer":"peer1"].merging(extra) { _, new in new }
}
private actor Fixture {
    private var queued: [Data] = []
    private var actions: [String] = []
    private var stale = false
    func enqueue(_ data: Data) { queued.append(data) }
    func log() -> [String] { actions }
    func corruptNext() { stale = true }
    func command(_ data: Data) throws -> Data {
        let p = try JSONSerialization.jsonObject(with: data) as! [String:Any]
        if p["op"] as? String == "call_events" {
            let a = try queued.map { try JSONSerialization.jsonObject(with:$0) }; queued.removeAll()
            return try JSONSerialization.data(withJSONObject:["ok":true,"value":a])
        }
        precondition(p["op"] as? String == "call_control")
        let c = p["control"] as! [String:Any], action = c["action"] as! String
        actions.append(action)
        let generation = (c["generation"] as? UInt32 ?? 0) + (action == "restart" ? 1 : 0)
        let responseID = stale ? String(repeating:"f",count:32) : id; stale = false
        return try JSONSerialization.data(withJSONObject:["ok":true,"value":["id":responseID,"generation":generation]])
    }
}
@MainActor private final class Media: SpyderCallMediaPort {
    var consent = false; var closed = false; var rejectICE = false; var ready = false
    var remote: [SpyderCallICE] = []; var offers = 0; var answers = 0; var audio = false
    func grantConsent() { precondition(!closed); consent = true }
    func prepare(kind: SpyderCallKind) async throws { precondition(consent && !closed) }
    func makeOffer(restart: Bool) async throws -> String { precondition(consent && !closed); offers += 1; ready = false; return sdp }
    func makeAnswer() async throws -> String { precondition(consent && ready && !closed); answers += 1; return sdp }
    func applyRemote(_ sdp: String, isOffer: Bool) async throws { precondition(consent && !closed); ready = true }
    func addRemote(_ ice: SpyderCallICE) async throws { precondition(ready && !closed); remote.append(ice) }
    func validateLocalICE(_ candidate: String) throws { if rejectICE { throw SpyderCallBridge.Failure.rejected } }
    func setAudioSessionActive(_ active: Bool) { audio = active }
    func setMicrophoneEnabled(_ enabled: Bool) {}
    func setVideoEnabled(_ enabled: Bool) {}
    func close() { closed = true; audio = false }
}
@main @MainActor private struct Tests {
    static func add(_ f: Fixture, _ e: [String:Any]) async throws { let data = try JSONSerialization.data(withJSONObject:e); await f.enqueue(data) }
    static func expectReject(_ f: () async throws -> Void) async { do { try await f(); fatalError("expected rejection") } catch {} }
    static func main() async throws {
        let f = Fixture(); let bridge = SpyderCallBridge(command: { try await f.command($0) }); var media: Media?; var created = 0
        let host = SpyderForegroundCalls(bridge:bridge) { _,_ in created += 1; let m = Media(); media = m; return m }
        // An invitation and ICE alone cannot construct media or enable capture.
        try await add(f,notice("invite",extra:["kind":"voice","identity":identity]))
        try await add(f,notice("ice",extra:["candidate":ice.candidate,"mid":ice.mid,"mline":ice.mline]))
        try await host.poll(); precondition(host.state == .ringing && host.remoteIdentity == identity && created == 0)
        await expectReject { try await host.start(peer:"peer1",kind:.voice) }
        try await host.accept(); precondition(host.state == .connecting && created == 1 && media?.consent == true && media?.remote.isEmpty == true)
        let token = host.mediaToken!
        host.localCandidate(ice,token:token,generation:0); host.mediaConnected(token:token,generation:0)
        try await host.poll(); let before = await f.log(); precondition(before == ["accept"])
        try await add(f,notice("apply_offer",extra:["sdp":sdp])); try await host.poll()
        let log = await f.log(); precondition(log == ["accept","remote_applied","answer","ice","connected"])
        precondition(host.state == .active && media?.remote == [ice] && media?.answers == 1)
        host.audioSessionActive(true); precondition(media?.audio == true)
        host.mediaDisconnected(token:token,generation:0); try await host.poll(); precondition(host.state == .reconnecting)
        try await add(f,notice("apply_offer",generation:1,extra:["sdp":sdp])); try await host.poll(); precondition(host.generation == 1)
        host.mediaConnected(token:token,generation:0); try await host.poll(); precondition(host.state == .reconnecting)
        host.mediaConnected(token:token,generation:1); try await host.poll(); precondition(host.state == .active)
        try await add(f,notice("closed",generation:1,extra:["reason":"hangup"])); try await host.poll(); precondition(host.state == .idle && media?.closed == true && media?.audio == false)
        // Outgoing offer, authenticated answer, caller-only ICE restart.
        try await host.start(peer:"peer1",kind:.video); precondition(host.state == .outgoing && media?.offers == 1)
        let second = host.mediaToken!; host.mediaConnected(token:token,generation:0)
        try await add(f,notice("apply_answer",extra:["sdp":sdp])); try await host.poll(); precondition(host.state == .connecting)
        host.mediaConnected(token:second,generation:0); try await host.poll(); precondition(host.state == .active)
        try await add(f,notice("restart")); try await host.poll(); precondition(host.state == .reconnecting && host.generation == 1 && media?.offers == 2)
        host.localCandidate(ice,token:second,generation:0) // stale callback ignored
        try await add(f,notice("apply_answer",generation:1,extra:["sdp":sdp])); try await host.poll()
        media?.rejectICE = true; host.localCandidate(ice,token:second,generation:1); precondition(media?.closed == true)
        await expectReject { try await host.poll() }; precondition(host.state == .idle)
        // Stale bridge ticket and malformed notices must fail closed.
        await f.corruptNext(); await expectReject { _ = try await bridge.control(.init(id:id,generation:0),.accept) }
        try await add(f,notice("invite",extra:["kind":"voice","identity":"not verified"])); await expectReject { try await host.poll() }
        try await host.start(peer:"peer1",kind:.voice); try await host.end(); precondition(media?.closed == true && host.state == .idle)
        host.shutdown(); await expectReject { try await host.start(peer:"peer1",kind:.voice) }
        print("PASS foreground call bridge: consent, SDP/ICE ordering, connect, ICE restart, stale callbacks, teardown and malformed responses (test transport/media only)")
    }
}
