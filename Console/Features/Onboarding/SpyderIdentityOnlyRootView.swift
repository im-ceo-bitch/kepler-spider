import SwiftUI
import NavigationOverlayKit

@MainActor struct SpyderIdentityOnlyRootView: View {
    @EnvironmentObject private var access: WalletAccess
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var passStore = SpyderIDStore()
    @State private var selected: WalletTab = .chats
    @ObservedObject private var passRouter = PassQuickRouter.shared
    @Binding var externalInvite: SpyderPendingIdentityInvite?
    @State private var inviteRequest: String?
    @State private var passRequest: PassQuickRouter.Request?

    private var unread: Int {
        guard access.unlocked, chat.candidateReady, access.identityTicket?.identityID == chat.activePersonaID else { return 0 }
        return chat.conversations.reduce(0) { min(9999, $0 + min(9999, max(0, $1.unread_count))) }
    }

    var body: some View {
        TabView(selection: $selected) {
            SpyderCandidateChatsRoot(isActive: selected == .chats)
                .tabItem { Label("Чаты", systemImage: "message") }.tag(WalletTab.chats).badge(unread)
            SpyderCandidateChatsRoot(isActive: selected == .contacts, contactsOnly: true, incomingInvite: $inviteRequest)
                .tabItem { Label("Контакты", systemImage: "person.2") }.tag(WalletTab.contacts)
            ZStack {
                if selected == .vault { SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, store: passStore) }
                else { Color.clear }
            }.tabItem { Label("Spider Pass", systemImage: "lock.shield") }.tag(WalletTab.vault)
            NavigationStack { SpyderUnifiedIdentityView() }
                .tabItem { Label("Spider ID", systemImage: "person.crop.circle") }.tag(WalletTab.identity)
        }
        .tint(WalletTheme.ink)
        .onAppear { openChat(); openPassShortcut(); routeExternalInvite() }
        .onChange(of: externalInvite) { _, _ in routeExternalInvite() }
        .onChange(of: chat.activePersonaID) { _, _ in inviteRequest = nil; routeExternalInvite() }
        .onChange(of: chat.candidateReady) { _, value in if !value { inviteRequest = nil } else { routeExternalInvite() } }
        .onChange(of: passRouter.request) { _, request in if request != nil { openPassShortcut() } }
        .onReceive(NotificationCenter.default.publisher(for: .spyderChatOpenRequested)) { _ in openChat() }
        .onChange(of: phase) { _, value in if value != .active { inviteRequest = nil }; if value == .background { passStore.lock() }; if value == .active { openChat(); routeExternalInvite() } }
        .onChange(of: access.unlocked) { _, value in if !value { inviteRequest = nil; passStore.lock() } }
        .onChange(of: selected) { _, value in if value != .vault { passRequest = nil; passStore.lock() } }
        .onDisappear { passStore.lock() }
    }
    private func routeExternalInvite() {
        guard let pending = externalInvite else { return }
        guard pending.valid() else { externalInvite = nil; return }
        guard phase == .active, access.unlocked, access.sessionReady, chat.candidateReady,
              access.identityTicket?.identityID == chat.activePersonaID else { return }
        externalInvite = nil
        guard pending.invite.identity != chat.activePersonaID else { return }
        inviteRequest = pending.invite.link; selected = .contacts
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
