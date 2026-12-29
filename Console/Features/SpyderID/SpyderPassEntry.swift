import Foundation

/// A short-lived, in-memory navigation request. Carries a destination only.
/// The vault session survives the first verified wallet binding, but rotates
/// on lock. A new wallet ticket alone can never authorize the destination.
struct SpyderPassEntry<Route> {
    private struct Pending {
        let route: Route
        let session: UUID
        let date: Date
    }
    private var pending: Pending?

    static func isRecent(_ date: Date, now: Date = Date()) -> Bool {
        (0..<120).contains(now.timeIntervalSince(date))
    }

    @discardableResult
    mutating func begin(_ route: Route, session: UUID, requestedAt: Date, now: Date = Date()) -> Bool {
        if let prior = pending, prior.session != session || !Self.isRecent(prior.date, now: now) {
            cancel()
        }
        guard pending == nil, Self.isRecent(requestedAt, now: now) else { return false }
        pending = Pending(route: route, session: session, date: requestedAt)
        return true
    }

    mutating func take(session: UUID, authorized: Bool, active: Bool, captured: Bool = false, now: Date = Date()) -> Route? {
        guard let request = pending else { return nil }
        guard !captured, session == request.session, Self.isRecent(request.date, now: now) else {
            cancel()
            return nil
        }
        // A system authentication prompt can temporarily make the scene inactive.
        guard authorized, active else { return nil }
        cancel()
        return request.route
    }

    mutating func cancel() { pending = nil }
}
