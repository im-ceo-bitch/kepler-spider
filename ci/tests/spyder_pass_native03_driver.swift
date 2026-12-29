import Foundation

@main struct SpyderPassEntryTests {
    enum Route: CaseIterable { case library, search, capture, addPassword, addDocument, addNote }
    static func main() {
        let clock = Date(timeIntervalSince1970: 9000)
        let session = UUID()
        let next = UUID()
        for route in Route.allCases {
            var entry = SpyderPassEntry<Route>()
            precondition(!entry.begin(route, session: session, requestedAt: clock.addingTimeInterval(-120), now: clock))
            precondition(!entry.begin(route, session: session, requestedAt: clock.addingTimeInterval(1), now: clock))
            precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
            precondition(!entry.begin(.search, session: session, requestedAt: clock, now: clock))
            precondition(entry.take(session: session, authorized: false, active: true, now: clock) == nil)
            precondition(entry.take(session: session, authorized: true, active: false, now: clock) == nil)
            precondition(entry.take(session: session, authorized: true, active: true, now: clock.addingTimeInterval(119)) == route)
            precondition(entry.take(session: session, authorized: true, active: true, now: clock) == nil)
            precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
            precondition(entry.take(session: next, authorized: true, active: true, now: clock) == nil)
            precondition(entry.take(session: session, authorized: true, active: true, now: clock) == nil)
            precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
            precondition(entry.take(session: session, authorized: true, active: true, now: clock.addingTimeInterval(120)) == nil)
            precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
            entry.cancel()
            precondition(entry.take(session: session, authorized: true, active: true, now: clock) == nil)
            // Retry in the original session after the user cancels the Face ID prompt.
            precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
            precondition(entry.take(session: session, authorized: true, active: true, now: clock) == route)
            for active in [true, false] {
                precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
                precondition(entry.take(session: session, authorized: true, active: active, captured: true, now: clock) == nil)
                precondition(entry.take(session: session, authorized: true, active: true, now: clock) == nil)
                precondition(entry.begin(route, session: session, requestedAt: clock, now: clock))
                precondition(entry.take(session: session, authorized: true, active: true, now: clock) == route)
            }
            // No scene change or intervening take() is required to evict stale work.
            let later = clock.addingTimeInterval(120)
            precondition(entry.begin(.library, session: session, requestedAt: clock, now: clock))
            precondition(entry.begin(.search, session: session, requestedAt: later, now: later))
            precondition(entry.begin(route, session: next, requestedAt: later, now: later))
            precondition(entry.take(session: next, authorized: true, active: true, now: later) == route)
        }
        print("PASS one-shot vault navigation, prompt interruption, expiry, cancellation and lock")
    }
}
