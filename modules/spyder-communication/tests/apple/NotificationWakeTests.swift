import Foundation

@main @MainActor struct NotificationWakeTests {
    private actor Gate {
        var waits: [CheckedContinuation<Void, Never>] = []
        var count: Int { waits.count }
        func pause(_ duration: Duration) async {
            precondition(duration > .zero && duration <= .seconds(21_600))
            await withCheckedContinuation { waits.append($0) }
        }
        func finish() {
            let old = waits
            waits.removeAll()
            for c in old { c.resume() }
        }
    }
    private static func wait(_ condition: () async -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while !(await condition()) {
            precondition(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    static func main() async {
        var open = SpyderPushOpen()
        let t = Date(timeIntervalSince1970: 1000)
        // One APNs presentation, then the same notification is tapped as
        // SwiftUI is constructing a new scene. Only the tap may navigate.
        precondition(open.signal(delivered: t, at: t))
        precondition(!open.hasTap(at: t))
        for _ in 0..<100 { precondition(!open.signal(delivered: t, at: t)) }
        precondition(!open.takeWake(ready: false, at: t))
        open.receive(at: t)
        precondition(!open.signal(delivered: t, at: t.addingTimeInterval(1)))
        precondition(open.hasTap(at: t))
        precondition(open.takeWake(ready: true, at: t.addingTimeInterval(10)))
        precondition(!open.takeWake(ready: true, at: t.addingTimeInterval(11)))
        precondition(open.take(allowed: true, ready: true, at: t.addingTimeInterval(11)))
        precondition(!open.hasTap(at: t.addingTimeInterval(12)))
        for s in 1...64 { precondition(open.signal(delivered: t.addingTimeInterval(Double(s)), at: t)) }
        open.receive(at: t)
        open.clearTap()
        precondition(!open.take(allowed: true, ready: true, at: t))
        precondition(open.takeWake(ready: true, at: t))
        precondition(!open.takeWake(ready: true, at: t))
        print("PASS cold tap, manual tab, no navigation on foreground hint, distinct alerts coalesce")

        for offset in [-1.0, 120, 121] {
            open.clear()
            open.receive(at: t)
            open.signal(delivered: t, at: t)
            let late = t.addingTimeInterval(offset)
            precondition(!open.takeWake(ready: true, at: late))
            precondition(!open.take(allowed: true, ready: true, at: late))
            precondition(!open.takeWake(ready: true, at: t))
        }
        open.receive(at: t)
        open.signal(delivered: t, at: t)
        open.clear()
        precondition(!open.take(allowed: true, ready: true, at: t))
        precondition(!open.takeWake(ready: true, at: t))
        let valid: [String: Any] = ["alert": ["loc-key": "SPIDER_PUSH_GENERIC_BODY", "title": "Spider Messenger"], "sound": "default"]
        for extra in ["badge","category","content-available","mutable-content","thread-id","url","peer","sender","token"] {
            var other = valid
            other[extra] = 1
            precondition(!SpyderPushOpen.accepts(["spyder_event":"messenger_v2","aps":other]))
            precondition(!SpyderPushOpen.accepts(["spyder_event":"messenger_v2","aps":valid,extra:"x"]))
        }
        print("PASS lock, expiry, backwards clock and no routing authority in alert data")

        var cadence = SpyderPushCadence()
        for step in [15,30,60,120,240,300,300,300] {
            cadence.requested()
            precondition(cadence.delay(enabled: true, token: false, server: nil) == Double(step))
        }
        cadence.reset()
        precondition(cadence.delay(enabled: false, token: false, server: nil) == nil)
        precondition(cadence.delay(enabled: false, token: false, server: 50) == 50)
        precondition(cadence.delay(enabled: true, token: true, server: 21600) == 21600)
        precondition(cadence.delay(enabled: true, token: false, server: 600) == 600)
        let gate = Gate()
        let timer = SpyderPushTimer(sleep: { await gate.pause($0) })
        var calls = 0
        timer.arm(after: 30) { preconditionFailure("stale lease") }
        await wait { await gate.count == 1 }
        timer.arm(after: 300) { calls += 1 }
        await wait { await gate.count == 2 }
        await gate.finish()
        await wait { calls == 1 }
        timer.arm(after: 300) { preconditionFailure("ran while locked") }
        await wait { await gate.count == 1 }
        timer.cancel()
        await gate.finish()
        timer.arm(after: nil) { preconditionFailure("idle timer") }
        timer.arm(after: 2) { calls += 1 }
        await wait { await gate.count == 1 }
        await gate.finish()
        await wait { calls == 2 }
        print("PASS APNs backoff, consent removal, lease replacement and cancelled timers")
    }
}
