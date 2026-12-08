import Foundation
@main struct PassProductionChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ label: String) { precondition(value, label); checks += 1 }
        let pending = PassChatGPTStatus(state: "checking", code: "WORKING", models: [])
        let done = PassChatGPTStatus(state: "connected", code: "VERIFIED", models: ["openai/gpt-fixture"], model: "openai/gpt-fixture")
        check(PassChatGPTClient.pollDelay(0) == .milliseconds(250), "fast initial poll")
        check(PassChatGPTClient.pollDelay(3) == .milliseconds(250), "fast boundary")
        check(PassChatGPTClient.pollDelay(4) == .milliseconds(500), "medium boundary")
        check(PassChatGPTClient.pollDelay(12) == .seconds(1), "steady poll")
        check(PassChatGPTClient.canRecover(PassChatGPTError(code: "GATEWAY_UNREACHABLE")), "recover transport")
        check(!PassChatGPTClient.canRecover(PassChatGPTError(code: "PAIRING_DENIED")), "no retry auth")
        check(!PassChatGPTClient.canRecover(PassChatGPTError(code: "OPERATION_MISMATCH")), "no retry scope")
        var calls = 0
        let deadline = ContinuousClock().now.advanced(by: .seconds(5))
        let result = try await PassChatGPTClient.poll(pending, deadline: deadline) {
            calls += 1
            if calls == 1 { throw PassChatGPTError(code: "GATEWAY_UNREACHABLE") }
            return done
        }
        check(result.verified && calls == 2, "recover read-only status")
        calls = 0
        do {
            _ = try await PassChatGPTClient.poll(pending, deadline: ContinuousClock().now.advanced(by: .seconds(5))) {
                calls += 1; throw PassChatGPTError(code: "GATEWAY_UNREACHABLE")
            }; preconditionFailure("expected bounded failure")
        } catch let error as PassChatGPTError { check(error.code == "GATEWAY_UNREACHABLE" && calls == 3, "two retries only") }
        calls = 0
        do {
            _ = try await PassChatGPTClient.poll(pending, deadline: ContinuousClock().now) { calls += 1; return done }
            preconditionFailure("expected deadline")
        } catch let error as PassChatGPTError { check(error.code == "NETWORK_FAILURE" && calls == 0, "deadline") }
        calls = 0
        do {
            _ = try await PassChatGPTClient.poll(pending, deadline: ContinuousClock().now.advanced(by: .seconds(5))) { calls += 1; throw PassChatGPTError(code: "OPERATION_MISMATCH") }
            preconditionFailure("expected scope rejection")
        } catch let error as PassChatGPTError { check(error.code == "OPERATION_MISMATCH" && calls == 1, "fail closed") }
        let prompt = try PassChatPlan.prompt(input: String(repeating: "я", count: 1000), context: Array(repeating: String(repeating: "x", count: 500), count: 4), capture: false)
        check(prompt.utf8.count > 4000 && prompt.utf8.count <= 8192, "expanded context")
        var archive = PassChatArchive(); var thread = PassChatThread(); let first = PassChatTurn(request: "a", reply: "b")
        thread.turns = [first]; let inserted = try archive.put(thread); check(inserted, "initial write")
        let unchanged = try archive.put(thread); check(!unchanged, "unchanged no write")
        let next = PassChatTurn(request: "c", reply: "d"); thread.turns += [next, next]; let merged = try archive.put(thread)
        check(merged && archive.threads[0].turns.count == 2, "deduplicated merge")
        print("PASS \(checks) production scenarios")
    }
}
