import SwiftUI
import NavigationOverlayKit

@MainActor struct SpyderIdentityOnlyRootView: View {
    @EnvironmentObject private var access: WalletAccess
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    @StateObject private var passStore = SpyderIDStore()
    @State private var selected: WalletTab?
    @State private var inboxOpen: UUID?
    @State private var presentationID = UUID()
    @State private var atInbox = false
    @ObservedObject private var passRouter = PassQuickRouter.shared
    @Binding var externalInvite: SpyderLaunchInvitation
    @State private var passRequest: PassQuickRouter.Request?

    // Choose the landing tab without a second navigation when the provider starts.
    // Explicit tab choices, invitations and shortcuts always take precedence.
    private var initialTab: WalletTab {
        guard SpyderMessengerCutoverPolicy.nativeLinked, pendingAccount.isEmpty,
              !SpiderGenesisPolicy.registrationPending(), access.identityTicket != nil else { return .identity }
        return .chats
    }

    private var unread: Int {
        guard pendingAccount.isEmpty, access.unlocked, chat.isCandidateReady(for: access.identityTicket), access.identityTicket?.identityID == chat.activePersonaID else { return 0 }
        return chat.conversations.reduce(min(9999, chat.messageRequests.count)) { total, summary in
            let count = SpyderInboxPolicy.visibleUnread(summary.unread_count,
                                                        blocked: chat.nativeChatState[summary.id]?.privacy?.blocked)
            return min(9999, total + min(9999, count))
        }
    }

    var body: some View {
        let activeTab = selected ?? initialTab
        TabView(selection: Binding<WalletTab>(get: { selected ?? activeTab }, set: { tab in
            // A late provider response must not pull the user out of a tab
            // they chose while waiting for an invitation or notification.
            if tab != .contacts { externalInvite.hold() }
            if tab != .chats { clearPendingChatOpen() }
            selected = tab
        })) {
            SpyderCandidateChatsRoot(isActive: activeTab == .chats, notificationOpen: $inboxOpen,
                                     onRootAvailability: { atInbox = $0 })
                .tabItem { Label("Чаты", systemImage: "message") }.tag(WalletTab.chats).badge(unread)
            SpyderCandidateChatsRoot(isActive: activeTab == .contacts, contactsOnly: true, incomingInvite: inviteRequest,
                                     onInterruptedInvite: { if externalInvite.expiresAt == nil { externalInvite.interrupt(preview: true) } })
                .tabItem { Label("Контакты", systemImage: "person.2") }.tag(WalletTab.contacts)
            ZStack {
                if activeTab == .vault { SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, store: passStore) }
                else { Color.clear }
            }.tabItem { Label("Spider Pass", systemImage: "lock.shield") }.tag(WalletTab.vault)
            NavigationStack { SpyderUnifiedIdentityView() }
                .id(access.identitySessionEpoch)
                .tabItem { Label("Spider ID", systemImage: "person.crop.circle") }.tag(WalletTab.identity)
        }
        .tint(WalletTheme.ink)
        .onAppear { openChat(); openPassShortcut(); routeExternalInvite() }
        .onChange(of: externalInvite) { _, _ in routeExternalInvite() }
        .onChange(of: chat.activePersonaID) { _, _ in openChat(); routeExternalInvite() }
        .onChange(of: chat.candidateReady) { _, value in if value { openChat(); routeExternalInvite() } }
        .onChange(of: passRouter.request) { _, request in if request != nil { openPassShortcut() } }
        .onReceive(NotificationCenter.default.publisher(for: .spyderChatOpenRequested)) { _ in openChat() }
        .onChange(of: phase) { _, value in
            if value == .background { passStore.lock() }
            if value == .active { openChat(); openPassShortcut(); routeExternalInvite() }
        }
        .onChange(of: access.identitySessionEpoch) { _, epoch in
            if !passStore.matchesWalletEpoch(epoch) { passRequest = nil }
            passStore.invalidateWalletSession(epoch: epoch)
        }
        .onChange(of: access.unlocked) { _, value in if !value { passRequest = nil; passStore.lock() } }
        .onChange(of: activeTab) { _, value in if value != .vault { passRequest = nil; passStore.lock() } }
        .onChange(of: atInbox && activeTab == .chats && canRoute && chat.isCandidateReady(for: access.identityTicket), initial: true) { _, visible in
            SpyderInboxWake.showingChats(visible, scene: presentationID)
        }
        .onDisappear {
            SpyderInboxWake.showingChats(false, scene: presentationID)
            passStore.lock()
        }
    }
    private var canRoute: Bool {
        phase == .active && pendingAccount.isEmpty && access.unlocked && access.sessionReady &&
            !SpiderGenesisPolicy.registrationPending()
    }

    // Read a link only at handoff. An old sheet cannot consume a newer URL,
    // nor can a re-authenticated session inherit another session’s request.
    private var inviteRequest: Binding<String?> {
        let token = externalInvite.delivery
        return Binding(get: {
            guard let token, canRoute, selected == .contacts else { return nil }
            let ticket = access.identityTicket
            return externalInvite.link(for: token, ticket: ticket, providerOwner: chat.activePersonaID,
                                       active: canRoute, ready: chat.isCandidateReady(for: ticket))
        }, set: { value in
            if value == nil, let token { externalInvite.consume(token) }
        })
    }

    private func routeExternalInvite() {
        guard externalInvite.expiresAt != nil, canRoute else { return }
        let ticket = access.identityTicket
        guard externalInvite.prepare(ticket: ticket, providerOwner: chat.activePersonaID,
                                     active: canRoute, ready: chat.isCandidateReady(for: ticket)) else { return }
        selected = .contacts
    }

    private func clearPendingChatOpen() {
        SpyderInboxWake.pending.clearTap()
        inboxOpen = nil
    }

    private func openPassShortcut() {
        guard phase == .active else { return }
        guard access.sessionReady, access.unlocked, let request = passRouter.take() else { return }
        externalInvite.hold()
        clearPendingChatOpen()
        passRequest = request; selected = .vault
    }
    private func openChat() {
        guard canRoute, let ticket = access.identityTicket, chat.isCandidateReady(for: ticket),
              SpyderInboxWake.pending.take(allowed: chat.canOpenNotification(ticket), ready: true) else { return }
        externalInvite.hold()
        selected = .chats
        inboxOpen = UUID()
        chat.consumeMailboxWake(for: ticket)
    }
}

/// No recipient names, IDs or pasted content appear before confirmation.
struct SpyderInvitationNotice: View {
    @Binding var invitation: SpyderLaunchInvitation
    let connected: Bool
    let needsRegistration: Bool

    private var message: String {
        switch invitation.issue {
        case .interrupted:
            return sidText("Чтобы продолжить, открой ссылку приглашения ещё раз.",
                           "Open the invitation link again to continue.",
                           "Davom etish uchun taklif havolasini qayta oching.")
        case .invalid:
            return sidText("Приглашение не распознано. Попроси новую ссылку.",
                           "Invalid invitation. Ask for a new link.",
                           "Taklif aniqlanmadi. Yangi havola so‘rang.")
        case .expired:
            return sidText("Время ожидания истекло. Открой ссылку ещё раз.",
                           "This invitation timed out. Open the link again.",
                           "Kutish vaqti tugadi. Havolani qayta oching.")
        case .ownAddress:
            return sidText("Это твоя ссылка. Поделись ей с собеседником.",
                           "This is your link. Share it with a contact.",
                           "Bu sizning havolangiz. Uni suhbatdoshingizga yuboring.")
        case nil:
            if !SpyderMessengerCutoverPolicy.nativeLinked {
                return sidText("Для приглашения нужна версия Spyder с поддержкой чатов.",
                               "Open this invitation in a version of Spyder that supports chats.",
                               "Taklifni Spyder ilovasining chatlar mavjud versiyasida oching.")
            }
            if needsRegistration {
                return sidText("Чтобы открыть приглашение, заверши регистрацию в Spider ID.",
                               "Finish registration in Spider ID to open the invitation.",
                               "Taklifni ochish uchun Spider ID da ro‘yxatdan o‘tishni yakunlang.")
            }
            if invitation.held {
                return sidText("Приглашение можно открыть после подключения к чатам.",
                               "You can open your invitation once chats connect.",
                               "Chatlarga ulangach, taklifni ochishingiz mumkin.")
            }
            return sidText("Приглашение откроется после подключения к чатам.",
                           "Your invitation will open once chats connect.",
                           "Chatlarga ulangach, taklif ochiladi.")
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if connected && invitation.held {
                Button { invitation.resume() } label: {
                    Label(sidText("Открыть приглашение", "Open invitation", "Taklifni ochish"),
                          systemImage: "envelope.open")
                        .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("launch.invitation.open")
            } else {
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("launch.invitation.notice")
            }
            Button { invitation.discard() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(sidText("Закрыть приглашение", "Dismiss invitation", "Taklifni yopish"))
            .accessibilityIdentifier("launch.invitation.dismiss")
        }
        .foregroundStyle(WalletTheme.ink)
        .padding(.leading, WalletTheme.pageInset)
        .padding(.trailing, 8).padding(.vertical, 4)
        .background(WalletTheme.surface)
    }
}
