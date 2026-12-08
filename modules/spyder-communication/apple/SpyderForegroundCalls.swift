import Foundation

// The trusted native bridge is the only source of notices. No HTTP signaling,
// caller names from pushes, or media keys are accepted here.
public enum SpyderCallKind: String, Codable, Sendable { case voice, video }
public enum SpyderCallEnd: String, Codable, Sendable { case hangup, declined, busy, missed, failed }
public struct SpyderCallTicket: Codable, Equatable, Sendable {
    public let id: String
    public let generation: UInt32
    public init(id: String, generation: UInt32) { self.id = id; self.generation = generation }
    fileprivate var valid: Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } && generation <= 3
    }
}
public struct SpyderCallICE: Equatable, Sendable {
    public let candidate: String; public let mid: String; public let mline: UInt16
    public init(candidate: String, mid: String, mline: UInt16) { self.candidate = candidate; self.mid = mid; self.mline = mline }
    fileprivate var valid: Bool {
        candidate.hasPrefix("candidate:") && candidate.utf8.count <= 2048 && candidate.utf8.allSatisfy { (32...126).contains($0) } &&
        !mid.isEmpty && mid.utf8.count <= 64 && mid.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 } && mline <= 1
    }
}
public struct SpyderCallNotice: Decodable, Sendable {
    public enum Kind: String, Decodable, Sendable { case invite, applyOffer = "apply_offer", applyAnswer = "apply_answer", ice, restart, connected, reconnecting, closed }
    public let type: Kind; public let peer: String; public let id: String; public let generation: UInt32
    public let kind: SpyderCallKind?; public let identity: String?; public let sdp: String?
    public let candidate: String?; public let mid: String?; public let mline: UInt16?; public let reason: SpyderCallEnd?
    public var ticket: SpyderCallTicket { .init(id: id, generation: generation) }
    fileprivate func validate() throws {
        guard ticket.valid, !peer.isEmpty, peer.utf8.count <= 128 else { throw SpyderCallBridge.Failure.malformed }
        switch type {
        case .invite:
            guard generation == 0, kind != nil, let identity, identity.utf8.count == 64, identity.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw SpyderCallBridge.Failure.malformed }
        case .applyOffer, .applyAnswer:
            guard let sdp, sdp.hasPrefix("v=0"), sdp.utf8.count <= 12 * 1024 else { throw SpyderCallBridge.Failure.malformed }
        case .ice:
            guard let candidate, let mid, let mline, SpyderCallICE(candidate: candidate, mid: mid, mline: mline).valid else { throw SpyderCallBridge.Failure.malformed }
        case .closed: guard reason != nil else { throw SpyderCallBridge.Failure.malformed }
        default: break
        }
    }
}
public struct SpyderCallBridge: Sendable {
    public enum Failure: Error { case rejected, malformed, busy, stale, overflow, unavailable }
    private struct Envelope<T: Decodable>: Decodable { let ok: Bool; let value: T? }
    private let command: @Sendable (Data) async throws -> Data
    public init(command: @escaping @Sendable (Data) async throws -> Data) { self.command = command }
    private func request<T: Decodable>(_ object: [String: Any]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: object)
        let response = try await command(data)
        guard !response.isEmpty, response.count <= 4 * 1024 * 1024 else { throw Failure.malformed }
        let reply = try JSONDecoder().decode(Envelope<T>.self, from: response)
        guard reply.ok, let value = reply.value else { throw Failure.rejected }
        return value
    }
    public func start(peer: String, kind: SpyderCallKind, sdp: String) async throws -> SpyderCallTicket {
        guard !peer.isEmpty, peer.utf8.count <= 128, sdp.hasPrefix("v=0"), sdp.utf8.count <= 12 * 1024 else { throw Failure.malformed }
        let ticket: SpyderCallTicket = try await request(["op":"call_control", "control":["action":"start", "peer":peer, "kind":kind.rawValue, "sdp":sdp]])
        guard ticket.valid, ticket.generation == 0 else { throw Failure.malformed }; return ticket
    }
    public enum Action: Sendable {
        case accept, answer(String), ice(SpyderCallICE), remoteApplied, connected, disconnected, restart(String), end(SpyderCallEnd)
    }
    public func control(_ ticket: SpyderCallTicket, _ action: Action) async throws -> SpyderCallTicket {
        guard ticket.valid else { throw Failure.malformed }
        var control: [String: Any] = ["id":ticket.id, "generation":ticket.generation]
        var expected = ticket.generation
        switch action {
        case .accept: control["action"] = "accept"
        case .answer(let sdp), .restart(let sdp):
            guard sdp.hasPrefix("v=0"), sdp.utf8.count <= 12 * 1024 else { throw Failure.malformed }
            if case .restart = action { guard expected < 3 else { throw Failure.stale }; expected += 1; control["action"] = "restart" }
            else { control["action"] = "answer" }
            control["sdp"] = sdp
        case .ice(let ice):
            guard ice.valid else { throw Failure.malformed }
            control["action"] = "ice"; control["candidate"] = ice.candidate; control["mid"] = ice.mid; control["mline"] = ice.mline
        case .remoteApplied: control["action"] = "remote_applied"
        case .connected: control["action"] = "connected"
        case .disconnected: control["action"] = "disconnected"
        case .end(let reason): control["action"] = "end"; control["reason"] = reason.rawValue
        }
        let next: SpyderCallTicket = try await request(["op":"call_control", "control":control])
        guard next.valid, next.id == ticket.id, next.generation == expected else { throw Failure.stale }; return next
    }
    public func events() async throws -> [SpyderCallNotice] {
        let result: [SpyderCallNotice] = try await request(["op":"call_events"])
        guard result.count <= 160 else { throw Failure.overflow }
        for event in result { try event.validate() }; return result
    }
}

/// A native port must enforce permissions, DTLS-SRTP, and the configured ICE
/// policy. Construction must not start camera capture or enable the microphone.
@MainActor public protocol SpyderCallMediaPort: AnyObject {
    func grantConsent()
    func prepare(kind: SpyderCallKind) async throws
    func makeOffer(restart: Bool) async throws -> String
    func makeAnswer() async throws -> String
    func applyRemote(_ sdp: String, isOffer: Bool) async throws
    func addRemote(_ ice: SpyderCallICE) async throws
    func validateLocalICE(_ candidate: String) throws
    func setAudioSessionActive(_ active: Bool)
    func setMicrophoneEnabled(_ enabled: Bool)
    func setVideoEnabled(_ enabled: Bool)
    func close()
}

/// Foreground call orchestration, independent of UIKit and the Wallet UI.
/// The host calls poll() on its foreground timer, and forwards WebRTC delegate
/// callbacks with the media token and *captured* ICE generation. No stale
/// callbacks from a previous peer connection may be relabelled as current.
@MainActor public final class SpyderForegroundCalls {
    public enum State: Equatable { case idle, ringing, outgoing, connecting, active, reconnecting }
    public typealias MediaFactory = @MainActor (SpyderCallKind, UUID) throws -> any SpyderCallMediaPort
    private let bridge: SpyderCallBridge; private let factory: MediaFactory
    public private(set) var state: State = .idle
    public private(set) var ticket: SpyderCallTicket?
    public private(set) var remoteIdentity: String?
    public private(set) var mediaToken: UUID?
    public private(set) var generation: UInt32 = 0
    private var media: (any SpyderCallMediaPort)?
    private var kind: SpyderCallKind?
    private var peer: String?
    private var caller = false
    private var remoteReady = false; private var localReady = false
    private var localICE: [SpyderCallICE] = []; private var remoteICE: [SpyderCallICE] = []
    private var connectedPending = false; private var disconnectedPending = false
    private var operation = false; private var ending = false; private var epoch = UUID(); private var stopped = false
    private var callbackFailed = false
    public init(bridge: SpyderCallBridge, factory: @escaping MediaFactory) { self.bridge = bridge; self.factory = factory }
    private func begin() throws -> UUID {
        guard !stopped, !operation, !ending else { throw SpyderCallBridge.Failure.busy }
        operation = true; return epoch
    }
    private func check(_ e: UUID) throws {
        guard !stopped, epoch == e, !callbackFailed, !Task.isCancelled else { throw SpyderCallBridge.Failure.stale }
    }
    private func reset() {
        // Disable capture synchronously before waiting for any network operation.
        epoch = UUID(); media?.close(); media = nil; mediaToken = nil; ticket = nil; peer = nil; kind = nil; remoteIdentity = nil
        state = .idle; caller = false; generation = 0; remoteReady = false; localReady = false
        localICE.removeAll(); remoteICE.removeAll(); connectedPending = false; disconnectedPending = false; callbackFailed = false
    }
    private func fail(_ e: UUID) async {
        guard epoch == e else { return }
        let old = ticket; reset()
        if let old { _ = try? await bridge.control(old, .end(.failed)) }
    }
    /// Lock/logout/background teardown. Owner must also close the Native Host
    /// on logout. Never reopen a stopped coordinator for another identity.
    public func shutdown() { stopped = true; reset() }
    private func makeMedia(_ kind: SpyderCallKind) throws {
        let token = UUID(); mediaToken = token
        let port = try factory(kind, token); media = port; port.grantConsent()
    }
    public func start(peer: String, kind: SpyderCallKind) async throws {
        guard state == .idle else { throw SpyderCallBridge.Failure.busy }
        let e = try begin(); defer { operation = false }
        do {
            self.peer = peer; self.kind = kind; caller = true; state = .outgoing
            try makeMedia(kind); guard let media else { throw SpyderCallBridge.Failure.unavailable }
            try await media.prepare(kind: kind); try check(e)
            let sdp = try await media.makeOffer(restart: false); try check(e)
            let t = try await bridge.start(peer: peer, kind: kind, sdp: sdp)
            do { try check(e) } catch { _ = try? await bridge.control(t, .end(.failed)); throw error }
            ticket = t; localReady = true
        } catch { await fail(e); throw error }
    }
    public func accept() async throws {
        guard state == .ringing, let ticket, let kind else { throw SpyderCallBridge.Failure.stale }
        let e = try begin(); defer { operation = false }
        do {
            try makeMedia(kind); state = .connecting
            guard let media else { throw SpyderCallBridge.Failure.unavailable }
            try await media.prepare(kind: kind); try check(e)
            _ = try await bridge.control(ticket, .accept); try check(e)
        } catch { await fail(e); throw error }
    }
    public func end(reason: SpyderCallEnd = .hangup) async throws {
        guard !stopped, !ending else { throw SpyderCallBridge.Failure.busy }
        ending = true; defer { ending = false }
        let old = ticket; reset()
        if let old { _ = try await bridge.control(old, .end(reason)) }
    }
    public func audioSessionActive(_ active: Bool) { media?.setAudioSessionActive(active) }
    public func microphone(_ enabled: Bool) { media?.setMicrophoneEnabled(enabled) }
    public func video(_ enabled: Bool) { media?.setVideoEnabled(enabled) }
    public func localCandidate(_ value: SpyderCallICE, token: UUID, generation: UInt32) {
        guard !stopped, token == mediaToken, generation == self.generation, let media else { return }
        do {
            guard value.valid else { throw SpyderCallBridge.Failure.malformed }; try media.validateLocalICE(value.candidate)
            if !localICE.contains(value) {
                guard localICE.count < 128 else { throw SpyderCallBridge.Failure.overflow }; localICE.append(value)
            }
        } catch { callbackFailed = true; media.close() }
    }
    public func mediaConnected(token: UUID, generation: UInt32) {
        guard token == mediaToken, generation == self.generation, !stopped, state != .active else { return }; connectedPending = true
    }
    public func mediaDisconnected(token: UUID, generation: UInt32) {
        guard token == mediaToken, generation == self.generation, !stopped else { return }
        connectedPending = false; if state == .active { disconnectedPending = true }
    }
    private func prepareRestart(_ newGeneration: UInt32) {
        generation = newGeneration; localICE.removeAll(); remoteICE.removeAll(); remoteReady = false; localReady = false
        connectedPending = false; disconnectedPending = false; state = .reconnecting
    }
    private func process(_ notice: SpyderCallNotice, _ e: UUID) async throws {
        if notice.type == .invite {
            guard state == .idle, let kind = notice.kind else { return }
            self.kind = kind; ticket = notice.ticket; peer = notice.peer; remoteIdentity = notice.identity; state = .ringing; return
        }
        guard let current = ticket, current.id == notice.id, notice.peer == peer else { return }
        if notice.type == .closed { reset(); return }
        if notice.type == .applyOffer, !caller, notice.generation == generation + 1, state == .active || state == .reconnecting {
            prepareRestart(notice.generation); ticket = notice.ticket
        }
        guard notice.generation == generation else { return }
        switch notice.type {
        case .applyOffer, .applyAnswer:
            guard !remoteReady, let media, let sdp = notice.sdp, state != .ringing, (notice.type == .applyAnswer) == caller else { throw SpyderCallBridge.Failure.stale }
            if state == .outgoing { state = .connecting }
            try await media.applyRemote(sdp, isOffer: notice.type == .applyOffer); try check(e)
            _ = try await bridge.control(notice.ticket, .remoteApplied); try check(e); remoteReady = true
            if !caller {
                let answer = try await media.makeAnswer(); try check(e)
                _ = try await bridge.control(notice.ticket, .answer(answer)); try check(e); localReady = true
            }
        case .ice:
            guard let candidate = notice.candidate, let mid = notice.mid, let mline = notice.mline else { throw SpyderCallBridge.Failure.malformed }
            let value = SpyderCallICE(candidate: candidate, mid: mid, mline: mline)
            if !remoteICE.contains(value) { guard remoteICE.count < 128 else { throw SpyderCallBridge.Failure.overflow }; remoteICE.append(value) }
        case .restart:
            guard caller, let media, generation < 3, state == .active || state == .reconnecting else { return }
            prepareRestart(generation + 1)
            let sdp = try await media.makeOffer(restart: true); try check(e)
            ticket = try await bridge.control(current, .restart(sdp)); try check(e); localReady = true
        case .connected: break // already applied after the matching native callback
        case .reconnecting: state = .reconnecting
        case .invite, .closed: break
        }
    }
    public func poll() async throws {
        guard !operation, !stopped, !ending else { return }
        let e = try begin(); defer { operation = false }
        do {
            try check(e)
            let notices = try await bridge.events(); try check(e)
            for notice in notices { try await process(notice, e); if epoch != e { return }; try check(e) }
            guard let ticket, let media else { return }
            if remoteReady {
                while !remoteICE.isEmpty { let next = remoteICE.removeFirst(); try await media.addRemote(next); try check(e) }
            }
            if localReady {
                while !localICE.isEmpty { let next = localICE.removeFirst(); _ = try await bridge.control(ticket, .ice(next)); try check(e) }
            }
            if remoteReady, localReady, connectedPending {
                connectedPending = false; _ = try await bridge.control(ticket, .connected); try check(e); state = .active
            }
            if disconnectedPending, state == .active {
                disconnectedPending = false; _ = try await bridge.control(ticket, .disconnected); try check(e); state = .reconnecting
            }
        } catch { await fail(e); throw error }
    }
}
