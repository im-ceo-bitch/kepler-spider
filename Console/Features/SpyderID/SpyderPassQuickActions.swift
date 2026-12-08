import SwiftUI
import AppIntents
import Combine

// Only a route enum crosses the system boundary. No secret parameters/results or donation.
enum PassQuickMode: String { case capture, search, library }
@MainActor final class PassQuickRouter: ObservableObject {
    static let shared = PassQuickRouter()
    struct Request: Equatable { let id = UUID(); let mode: PassQuickMode; let date = Date() }
    @Published private(set) var request: Request?
    func open(_ mode: PassQuickMode) { request = Request(mode: mode) }
    func take() -> Request? {
        defer { request = nil }
        guard let request, abs(Date().timeIntervalSince(request.date)) < 120 else { return nil }
        return request
    }
}
struct OpenPassCaptureIntent: AppIntent {
    static var title: LocalizedStringResource = "Save in Spyder Pass"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor func perform() async throws -> some IntentResult { PassQuickRouter.shared.open(.capture); return .result() }
}
struct OpenPassSearchIntent: AppIntent {
    static var title: LocalizedStringResource = "Find in Spyder Pass"
    static var openAppWhenRun = true
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @MainActor func perform() async throws -> some IntentResult { PassQuickRouter.shared.open(.search); return .result() }
}
struct SpyderPassShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenPassCaptureIntent(), phrases: ["Save in \(.applicationName)", "Сохранить в \(.applicationName)"], shortTitle: "Save in Pass", systemImageName: "lock.badge.plus")
        AppShortcut(intent: OpenPassSearchIntent(), phrases: ["Find in \(.applicationName)", "Найти в \(.applicationName)"], shortTitle: "Find in Pass", systemImageName: "magnifyingglass")
    }
}
