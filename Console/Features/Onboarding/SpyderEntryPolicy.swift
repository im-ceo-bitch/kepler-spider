import Foundation

/// Navigation intent only; never a session or an authorization decision.
enum SpyderEntryAction: Equatable {
    case browser(SpyderBrowserAuthMethod)
    case localCreate
    case storedKey
    case recoveryWords
}
enum SpyderEntryIntent: Equatable {
    case create, existing
    func permits(_ action: SpyderEntryAction) -> Bool {
        if case .localCreate = action { return self == .create }
        return true
    }
}
