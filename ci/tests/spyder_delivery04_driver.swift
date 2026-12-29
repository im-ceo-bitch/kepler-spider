import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor private final class Slot: SpyderPushStorage {
    var record: SpyderPushRecord?
    var deny = false
    func read() throws -> SpyderPushRecord? { record }
    func write(_ saved: SpyderPushRecord?) throws {
        if deny { throw SpyderPushFailure.storage }
        record = saved
    }
}

private actor Endpoint {
    var log: [SpyderPushRequest] = []
    var next: SpyderPushFailure?
    var pause = false
    var pending: CheckedContinuation<Void, Never>?
    func fail(_ issue: SpyderPushFailure) { next = issue }
    func hold() { pause = true }
    func waiting() -> Bool { pending != nil }
    func release() { pending?.resume(); pending = nil }
    func send(_ request: SpyderPushRequest) async throws -> SpyderPushReceipt {
        log.append(request)
        if let next { self.next = nil; throw next }
        if pause {
            pause = false
            await withCheckedContinuation { pending = $0 }
        }
        let active = request.token != nil
        return .init(version: 1, sequence: request.sequence, active: active, routes: active ? 2 : 0,
                     expires_ms: active ? Int64(Date().timeIntervalSince1970 * 1000) + 300_000_000 : 0)
    }
}

@main enum DeliveryChecks {
    static let build = SpyderPushConfiguration(push_origin: "https://push.example.org", push_environment: "sandbox")
    static let owner = String(repeating: "9", count: 64)
    static let other = String(repeating: "a", count: 64)
    static func reject(_ block: () throws -> Void) {
        do { try block(); preconditionFailure("Accepted invalid input") } catch {}
    }

    static func crossCheck(_ arguments: [String]) throws {
        let grant = try SpyderPushGrant.read(Data(contentsOf: URL(fileURLWithPath: arguments[1])), owner: owner, build: build)
        let seq = Int64(arguments[2])!
        var record = SpyderPushRecord(grant: grant)
        record.sequence = seq
        let message = try SpyderPushRequest(record: record, token: seq == 3 ? nil : Data(repeating: UInt8(seq), count: 32))
        let request = try SpyderPushHTTP.makeRequest(message, grant: grant, build: build)
        precondition(request.url?.absoluteString == "https://push.example.org/v1/subscriptions")
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer " + grant.secret)
        if arguments.count == 3 { FileHandle.standardOutput.write(request.httpBody!) }
        else {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let receipt = try SpyderPushReceipt.checked(status: 200, body: data, request: message,
                                                        now: Int64(Date().timeIntervalSince1970 * 1000))
            precondition(receipt.routes == (seq == 3 ? 0 : 2))
        }
    }

    static func routing() {
        var path = SpyderPathChanges()
        precondition(!path.observe(.connected(1), running: false))
        precondition(!path.observe(.connected(1), running: true))
        precondition(path.observe(.connected(2), running: true))
        precondition(!path.observe(.offline, running: true))
        precondition(path.observe(.connected(1), running: false))
        var open = SpyderPushOpen()
        let time = Date()
        open.receive(at: time)
        precondition(!open.take(allowed: true, ready: false, at: time))
        precondition(open.take(allowed: true, ready: true, at: time.addingTimeInterval(60)))
        precondition(!open.take(allowed: true, ready: true))
        for allowed in [true,false] {
            open.receive(at: time)
            precondition(!open.take(allowed: allowed, ready: true, at: time.addingTimeInterval(allowed ? 120 : 10)))
            precondition(!open.take(allowed: true, ready: true, at: time))
        }
        let generic: [String:Any] = ["spyder_event":"messenger_v2","aps":["alert":["loc-key":"SPIDER_PUSH_GENERIC_BODY"]]]
        precondition(SpyderPushOpen.accepts(generic))
        var injected = generic
        injected["url"] = "spyder://contact"
        precondition(!SpyderPushOpen.accepts(injected))
        injected = generic
        injected["aps"] = ["alert":["loc-key":"SPIDER_PUSH_GENERIC_BODY", "title":"Some sender"]]
        precondition(!SpyderPushOpen.accepts(injected))
        injected["aps"] = ["alert":["loc-key":"SPIDER_PUSH_GENERIC_BODY", "title":"Spider Messenger"], "sound":"default"]
        precondition(SpyderPushOpen.accepts(injected))
        precondition(!SpyderPushOpen.accepts(["spyder_event":"messenger_v2","url":"spyder://contact"]))
        precondition(!SpyderPushOpen.accepts(["spyder_event":"chat"]))
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--worker-alert" {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard let event = try JSONSerialization.jsonObject(with: data) as? [String:Any],
                  SpyderPushOpen.accepts(event) else { throw SpyderPushFailure.invalid }
            return
        }
        if CommandLine.arguments.count > 1 { try crossCheck(CommandLine.arguments); return }
        routing()
        let grant = SpyderPushGrant(version: 1, owner: owner, secret: String(repeating: "f", count: 64),
                                    environment: "sandbox", origin: build.push_origin)
        let data = try JSONEncoder().encode(grant)
        for bad in ["http://x.org","https://a.workers.dev","https://workers.dev","https://x.org/",
                    "https://x.org:443","https://x.org@evil.net","https://x.org?a","https://127.0.0.1",
                    "https://x.org#fragment","https://a..org","https://X.org","https://x.org%2f"] {
            precondition(!SpyderPushConfiguration(push_origin: bad, push_environment: "sandbox").valid)
        }
        let slot = Slot(), host = Endpoint()
        let delivery = SpyderPushDelivery(build: build, storage: slot) { request, _, _ in try await host.send(request) }
        let first = Data(repeating: 0xab, count: 32), second = Data(repeating: 0xcd, count: 32)
        reject { try delivery.install(data, owner: other) }
        reject { try delivery.install(Data(repeating: 0, count: 2049), owner: owner) }
        try delivery.install(data, owner: owner)
        reject { try delivery.install(data, owner: owner) }
        await delivery.sync(owner: owner, enabled: true, token: first)
        precondition(delivery.state == .disabled && slot.record?.sequence == 0)
        try delivery.allow(owner: owner)
        await delivery.sync(owner: owner, enabled: true, token: nil)
        precondition(delivery.state == .waitingToken && slot.record?.sequence == 0)
        await host.fail(.stale(20))
        await delivery.sync(owner: owner, enabled: true, token: first)
        guard case .confirmed(let result) = delivery.state else { preconditionFailure() }
        precondition(result.sequence == 21 && result.routes == 2)
        let record = slot.record!
        let stored = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        precondition(!stored.contains("ababab") && !stored.contains(first.base64EncodedString()))
        let request = try SpyderPushRequest(record: record, token: first)
        for code in [200,204,301,401,403,409,422,429,500] {
            reject { _ = try SpyderPushReceipt.checked(status: code, body: Data("{}".utf8), request: request, now: 1) }
        }
        let wrong = SpyderPushReceipt(version: 1, sequence: 20, active: true, routes: 1, expires_ms: 2000)
        for response in [wrong, result] {
            reject { _ = try SpyderPushReceipt.checked(status: 200, body: JSONEncoder().encode(response),
                                                      request: request, now: 1500) }
        }
        await delivery.sync(owner: owner, enabled: true, token: first)
        precondition(slot.record?.sequence == 21)
        await host.hold()
        let rotation = Task { await delivery.sync(owner: owner, enabled: true, token: second) }
        while !(await host.waiting()) { await Task.yield() }
        await delivery.sync(owner: owner, enabled: false, token: nil)
        await host.release()
        await rotation.value
        precondition(delivery.state == .disabled && slot.record?.mayBeActive == false && slot.record?.sequence == 23)
        let log = await host.log
        precondition(log.map(\.sequence) == [1,21,22,23] && log.last?.token == nil)
        try delivery.allow(owner: owner)
        await delivery.sync(owner: owner, enabled: true, token: first)
        await host.fail(.unavailable)
        await delivery.sync(owner: owner, enabled: false, token: nil)
        precondition(delivery.state == .revokePending && slot.record?.mayBeActive == true && slot.record?.consent == false)
        reject { try delivery.remove(owner: owner) }
        delivery.lock()
        let restarted = SpyderPushDelivery(build: build, storage: slot) { req, _, _ in try await host.send(req) }
        await restarted.sync(owner: owner, enabled: false, token: nil)
        precondition(restarted.state == .disabled)
        try restarted.allow(owner: owner)
        slot.deny = true
        let previous = await host.log.count
        await restarted.sync(owner: owner, enabled: true, token: second)
        let count = await host.log.count
        precondition(count == previous && restarted.state == .storage)
        slot.deny = false
        await restarted.sync(owner: owner, enabled: true, token: second)
        await restarted.sync(owner: other, enabled: true, token: second)
        let last = await host.log.last
        precondition(last?.action == "unsubscribe" && last?.owner == owner && slot.record == nil)
        try restarted.install(data, owner: owner)
        try restarted.allow(owner: owner)
        await host.fail(.unknown)
        await restarted.sync(owner: owner, enabled: true, token: first)
        precondition(restarted.state == .unrecognized)
        await host.fail(.unknown)
        await restarted.sync(owner: owner, enabled: false, token: nil)
        try restarted.remove(owner: owner)
        precondition(slot.record == nil)
        try restarted.install(data, owner: owner)
        try restarted.allow(owner: owner)
        let changed = SpyderPushConfiguration(push_origin: "https://second.example.org", push_environment: "production")
        let different = SpyderPushDelivery(build: changed, storage: slot) { _, _, _ in preconditionFailure("leaked old grant") }
        await different.sync(owner: owner, enabled: true, token: second)
        precondition(different.state == .differentBuild && slot.record?.consent == false)
        try different.remove(owner: owner)
        precondition(slot.record == nil)
        print("PASS notification permission, owner, receipts, rotation race, offline revoke, restart, network paths and redirects")
    }
}
