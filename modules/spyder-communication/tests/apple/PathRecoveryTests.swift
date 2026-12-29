import Foundation

@main @MainActor struct PathRecoveryTests {
    private final class Gate {
        var suspended: CheckedContinuation<Void, Never>?
        func hold() async { await withCheckedContinuation { suspended = $0 } }
        func release() { suspended?.resume(); suspended = nil }
    }

    private static func wait(until ready: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Path worker stalled")
            await Task.yield()
        }
    }

    static func main() async {
        let wifi = SpyderPath.route(wifi: true, cellular: false, ethernet: false, other: false,
                                    loopback: false, ipv4: true, ipv6: true)
        let mobile = SpyderPath.route(wifi: false, cellular: true, ethernet: false, other: false,
                                      loopback: false, ipv4: true, ipv6: true)
        let ipv6 = SpyderPath.route(wifi: false, cellular: true, ethernet: false, other: false,
                                    loopback: false, ipv4: false, ipv6: true)
        var startup = SpyderPathChanges()
        precondition(!startup.observe(wifi, running: false))
        precondition(!startup.observe(.offline, running: false))
        precondition(startup.observe(wifi, running: false))
        var paths = SpyderPathChanges()
        precondition(paths.observe(wifi, running: true))
        precondition(!paths.observe(wifi, running: true))
        precondition(paths.observe(mobile, running: true))
        precondition(paths.observe(ipv6, running: true))
        precondition(!paths.observe(.offline, running: true))
        precondition(!paths.observe(.offline, running: true))
        precondition(paths.observe(ipv6, running: true))
        precondition(paths.observe(wifi, running: true))
        print("PASS path startup, Wi-Fi, cellular, IPv6 change, offline and same-route recovery")

        let worker = SpyderRecoveryWorker(), push = SpyderRecoveryWorker()
        let gate = Gate(), pushGate = Gate()
        var trace: [Int] = []
        var registrations = 0
        push.submit {
            registrations += 1
            await pushGate.hold()
        }
        worker.submit {
            trace.append(0)
            await gate.hold()
            trace.append(1)
        }
        await wait { gate.suspended != nil && pushGate.suspended != nil }
        for index in 2...129 {
            worker.submit { trace.append(index) }
            push.submit { registrations += 1 }
        }
        precondition(trace == [0])
        gate.release()
        await wait { trace.count >= 3 }
        precondition(trace == [0, 1, 129] && registrations == 1)
        pushGate.release()
        await wait { registrations == 2 }

        // Simulate native I/O that only returns after two changes in reachability.
        worker.submit {
            await gate.hold()
            precondition(Task.isCancelled)
            trace.append(130)
        }
        await wait { gate.suspended != nil }
        worker.submit { preconditionFailure("Obsolete route woke") }
        worker.cancel()
        worker.submit {
            precondition(!Task.isCancelled && trace.last == 130)
            trace.append(131)
        }
        gate.release()
        await wait { trace.last == 131 }
        worker.submit { preconditionFailure("Locked session woke") }
        worker.cancel()
        let fresh = SpyderRecoveryWorker()
        fresh.submit { trace.append(132) }
        await wait { trace.last == 132 }
        precondition(trace == [0, 1, 129, 130, 131, 132])
        print("PASS single trailing wake, push coalescing, cancellation, fresh session")
    }
}
