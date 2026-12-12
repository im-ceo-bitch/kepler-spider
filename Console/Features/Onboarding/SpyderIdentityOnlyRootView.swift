import SwiftUI
import NavigationOverlayKit

@MainActor struct SpyderIdentityOnlyRootView: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @StateObject private var passStore = SpyderIDStore()
    @State private var selected: WalletTab = .chats
    @ObservedObject private var passRouter = PassQuickRouter.shared
    @State private var passRequest: PassQuickRouter.Request?

    var body: some View {
        TabView(selection: $selected) {
            SpyderCandidateChatsRoot(isActive: selected == .chats)
                .tabItem { Label("Чаты", systemImage: "message") }.tag(WalletTab.chats)
            ZStack {
                if selected == .vault { SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, store: passStore) }
                else { Color.clear }
            }.tabItem { Label("Spider Pass", systemImage: "lock.shield") }.tag(WalletTab.vault)
            NavigationStack { SpyderUnifiedIdentityView() }
                .tabItem { Label("Spider ID", systemImage: "person.crop.circle") }.tag(WalletTab.identity)
        }
        .tint(WalletTheme.ink)
        .onAppear { openChat(); openPassShortcut() }
        .onChange(of: passRouter.request) { _, request in if request != nil { openPassShortcut() } }
        .onReceive(NotificationCenter.default.publisher(for: .spyderChatOpenRequested)) { _ in openChat() }
        .onChange(of: phase) { _, value in if value == .background { passStore.lock() }; if value == .active { openChat() } }
        .onChange(of: access.unlocked) { _, value in if !value { passStore.lock() } }
        .onChange(of: selected) { _, value in if value != .vault { passRequest = nil; passStore.lock() } }
        .onDisappear { passStore.lock() }
    }
    private func openPassShortcut() {
        guard access.sessionReady, access.unlocked, let request = passRouter.take() else { return }
        passRequest = request; selected = .vault
    }
    private func openChat() {
        guard access.sessionReady, access.unlocked, UserDefaults.standard.bool(forKey: "spyder.chat.push.open.pending") else { return }
        UserDefaults.standard.set(false, forKey: "spyder.chat.push.open.pending")
        selected = .chats
    }
}
