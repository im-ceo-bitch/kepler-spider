import Foundation

@MainActor private final class Backend: SpyderMessengerCandidateBackend {
    let id: String; var locked = false
    init(_ id: String = "owner") { self.id = id }
    func profile() async throws -> SpyderChatPerson { .init(id:id,name:id,username:id+".spyder") }
    func contacts() async throws -> [SpyderChatPerson] { [] }
    func conversations() async throws -> [SpyderConversationSummary] { [] }
    func search(prefix: String) async throws -> [SpyderChatPerson] { [] }
    func connect(name: String, expectedIdentity: String?) async throws -> SpyderChatPerson { try await profile() }
    func history(peer: String) async throws -> [SpyderServerMessage] { [] }
    func send(peer: String, text: String, clientID: String) async throws {}
    func markRead(peer: String, ids: Set<String>) async throws {}
    func typing(peer: String, active: Bool) async throws {}
    func presence(active: Bool) async throws {}
    func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func lock() { locked = true }
}

@MainActor private final class Gate {
    var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
    func waitUntilSuspended() async { while continuation == nil { await Task.yield() } }
}

@main struct ProvisioningLifecycleTests {
    @MainActor static func main() async throws {
        #if !SPYDER_MESSENGER_V2
        let blocked = Backend()
        do { try SpyderMessengerCandidateRegistry.install(blocked); fatalError("provider installed without native target") } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        do { _ = try SpyderMessengerCandidateRegistry.require(); fatalError("provider returned without native target") } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        do { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { fatalError("provider created without native target") }; fatalError("provisioning accepted") } catch SpyderMessengerCutoverPolicy.Failure.unavailable {}
        precondition(SpyderMessengerCandidateRegistry.provider == nil)
        print("PASS native-only registry: no linked target, no provider, no fallback")
        #else
        let first = Backend(); let second = Backend(); let gate = Gate()
        let late = Task { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { await gate.wait(); return first } }
        await gate.waitUntilSuspended()
        do { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { second }; fatalError("concurrent startup accepted") } catch {}
        SpyderMessengerCandidateRegistry.lock()
        _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { second }
        gate.release()
        do { try await late.value; fatalError("stale startup accepted") } catch {}
        precondition(first.locked && !second.locked)
        precondition(SpyderMessengerCandidateRegistry.provider === second)
        SpyderMessengerCandidateRegistry.lock(); precondition(second.locked)
        let wrong = Backend("wrong")
        do { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { wrong }; fatalError("wrong identity accepted") } catch {}
        precondition(wrong.locked && SpyderMessengerCandidateRegistry.provider == nil)
        let cancelled = Backend(); let cancelGate = Gate()
        let task = Task { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{true}) { await cancelGate.wait(); return cancelled } }
        await cancelGate.waitUntilSuspended(); task.cancel(); cancelGate.release()
        do { try await task.value; fatalError("cancelled startup accepted") } catch {}
        precondition(cancelled.locked && SpyderMessengerCandidateRegistry.provider == nil)
        let locked = Backend()
        do { _ = try await SpyderMessengerCandidateRegistry.provision(expectedIdentity:"owner",stillUnlocked:{false}) { fatalError("started locked context") }; fatalError("locked context accepted") } catch {}
        precondition(!locked.locked && SpyderMessengerCandidateRegistry.provider == nil)
        print("PASS provisioning lifecycle: duplicate, stale, wrong owner, cancellation, lock (test backend only)")
        #endif
    }
}
