import SwiftUI
import UIKit
import NavigationOverlayKit

/// Independent feature roots: financial navigation never replaces a conversation.
/// Only short, transactional workflows are presented modally.
private enum SpyderWalletPage: Hashable {
    case center, accounts, security, addressBook, settings, activity, asset(SpyderChain), notification(String)
}

private enum SpyderNetworkPage: Hashable {
    case identity, chat(WalletContact), contact(WalletContact)
}

@MainActor
struct WalletRootView: View {
    private enum Platform { case wallet, pay }
    @State private var platform: Platform = .wallet
    @State private var requestedCards = false
    @StateObject private var payModel = SpyderPayModel()
    @StateObject private var passStore = SpyderIDStore()
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var chat: SpyderChatStore
    @State private var showingLinkInvite = false
    @State private var inviteAfterTouch = false
    @State private var pendingChatRoute: WalletContact?
    @State private var pendingChatOwner: String?
    @State private var pendingChatServer: String?
    @State private var selectedTab: WalletTab = .wallet
    @State private var menuPresented = false
    @State private var passRootAvailable = false
    @State private var chatsRootAvailable = false
    @State private var identityRootAvailable = false
    private var menuAvailable: Bool {
        guard scenePhase == .active, presented == nil, !showingLinkInvite else { return false }
        if platform == .pay { return !payModel.busy }
        switch selectedTab {
        case .wallet: return walletPath.isEmpty
        case .chats: return networkPath.isEmpty && chatsRootAvailable
        case .vault: return passRootAvailable
        case .identity: return identityRootAvailable
        }
    }
    private var menuConfiguration: OverlayConfiguration {
        var config = OverlayConfiguration.reference
        config.edgeSwipeEnabled = menuAvailable
        return config
    }
    private func openMenu() { if menuAvailable { menuPresented = true } }
    private func switchToWallet() {
        guard platform == .pay, !payModel.busy else { return }
        payModel.lock(); requestedCards = false; platform = .wallet; menuPresented = false
    }
    private func switchToPay(cards: Bool = false) {
        guard !payModel.busy, presented == nil, !showingLinkInvite else { return }
        menuPresented = false; passRequest = nil; passStore.lock()
        requestedCards = cards; platform = .pay; openRequestedCards()
    }
    private func selectMenuTab(_ tab: WalletTab) {
        switchToWallet()
        menuPresented = false
        selectedTab = tab
    }
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if platform == .pay {
                    OverlaySidebarHeading("Spider Pay")
                    OverlaySidebarRow("Spider Wallet", systemImage: "wallet.pass", style: .primary) { switchToWallet() }
                } else {
                OverlaySidebarRow("Spider Pay", systemImage: "creditcard", style: .primary) { switchToPay() }
                OverlaySidebarRow("Кошелёк", systemImage: "wallet.pass", style: .primary) { selectMenuTab(.wallet) }
                OverlaySidebarRow("Чаты", systemImage: "message", style: .primary) { selectMenuTab(.chats) }
                OverlaySidebarRow("Spider Pass", systemImage: "lock.shield", style: .primary) { selectMenuTab(.vault) }
                OverlaySidebarRow("Spider ID", systemImage: "person.crop.circle", style: .primary) { selectMenuTab(.identity) }
                OverlaySidebarHeading("Spider Pass")
                OverlaySidebarRow("Библиотека", systemImage: "folder") {
                    selectMenuTab(.vault); passRouter.open(.library)
                }
                OverlaySidebarHeading("Кошелёк")
                OverlaySidebarRow("История", systemImage: "clock") {
                    selectMenuTab(.wallet); walletPath = [.activity]
                }
                OverlaySidebarRow("Настройки", systemImage: "gear") {
                    selectMenuTab(.wallet); walletPath = [.settings]
                }
                }
            }.padding(.leading, 27).padding(.trailing, 10).padding(.top, 28).padding(.bottom, 24)
        }.scrollIndicators(.hidden)
    }
    @ObservedObject private var passRouter = PassQuickRouter.shared
    @State private var passRequest: PassQuickRouter.Request?
    @State private var walletPath: [SpyderWalletPage] = []
    @State private var networkPath: [SpyderNetworkPage] = []
    @State private var presented: WalletModal?
    @State private var sendChain: SpyderChain?
    @State private var selectedContact = WalletContact(id: "", name: "Не выбран", handle: "", letter: "", preview: "", time: "")

    private var tabs: some View {
        // System tab bar (Liquid Glass on iOS 26, standard native bar on iOS 17–18).
        // Do not override UITabBarAppearance or add a custom glass/material background.
        TabView(selection: $selectedTab) {
            walletNavigation
                .tint(WalletTheme.ink)
                .tabItem { Label("Кошелёк", systemImage: "wallet.pass") }
                .tag(WalletTab.wallet)
            networkNavigation
                .tint(WalletTheme.ink)
                .environment(\.spyderChatSectionActive, selectedTab == .chats && presented == nil && !showingLinkInvite)
                .tabItem { Label("Чаты", systemImage: "message") }
                .tag(WalletTab.chats)
            // Unmount the sensitive vault when another tab is selected, even if TabView caches it.
            ZStack {
                if selectedTab == .vault {
                    SpyderIDVisualPreview(tabRoot: true, quickRequest: passRequest, onRootAvailability: { passRootAvailable = $0 }, store: passStore)
                }
                else { Color.clear }
            }
            .tabItem { Label("Сейф", systemImage: "lock.shield") }
            .tag(WalletTab.vault)
            ZStack {
                if selectedTab == .identity {
                    NavigationStack {
                        SpyderIdentityHubView(onOpenVault: { selectedTab = .vault }, onOpenCards: {
                            switchToPay(cards: true)
                        }, onRootAvailability: { identityRootAvailable = $0 })

                    }
                } else { Color.clear }
            }
            .tabItem { Label("Spider ID", systemImage: "person.crop.circle") }
            .tag(WalletTab.identity)
        }
        .modifier(SpyderNativeTabPolicy(allowsMinimization:
            selectedTab == .chats && networkPath.isEmpty && presented == nil && !showingLinkInvite))
        .tint(WalletTheme.ink)
    }

    private var modalBinding: Binding<WalletModal?> {
        Binding(get: { presented == .touch ? nil : presented }, set: { value in
            if presented != .touch { presented = value }
        })
    }

    private var touchBinding: Binding<Bool> {
        Binding(get: { presented == .touch }, set: { value in
            if !value && presented == .touch { presented = nil }
        })
    }

    // Keep opaque view boundaries: one monolithic modifier expression exceeds
    // the Xcode Release type-checker budget. No type erasure or identity resets.
    private var overlayRoot: some View {
        NavigationOverlay(isPresented: $menuPresented, configuration: menuConfiguration) {
            Group {
                if platform == .pay { SpyderPayRootView(model: payModel, onMenu: openMenu) }
                else { tabs }
            }.environment(\.spyderOpenMenu, { openMenu() })
        } menu: { sidebar } closedControls: { EmptyView() } openControls: { EmptyView() }
        .onChange(of: menuAvailable) { _, available in if !available { menuPresented = false } }
        .onChange(of: selectedTab) { _, _ in menuPresented = false }
    }

    private var modalRoot: some View {
        overlayRoot
        .sheet(item: modalBinding) { modal in
            modalView(modal)
                .spyderNativeSheetChrome()
        }
        .fullScreenCover(isPresented: touchBinding, onDismiss: {
            if inviteAfterTouch { inviteAfterTouch = false; showingLinkInvite = true }
            else { openPendingChatRoute() }
        }) {
            WalletTouchView(onConnect: { contact in
                queueChatRoute(contact)
                presented = nil
            }, onAlternative: {
                inviteAfterTouch = true
                presented = nil
            })
        }
        .sheet(isPresented: $showingLinkInvite, onDismiss: { openPendingChatRoute() }) {
            SpyderInvitePage(onOpen: { person in
                queueChatRoute(person)
                showingLinkInvite = false
            })
        }
    }

    private var shortcutRoot: some View {
        modalRoot
        .onChange(of: passRouter.request) { _, request in if request != nil { openPassShortcut() } }
        .onChange(of: presented) { _, value in if value == nil { openPassShortcut() } }
        .onChange(of: showingLinkInvite) { _, value in if !value { openPassShortcut() } }
        .onChange(of: chat.pendingInviteCode) { _, code in
            if !SpyderMessengerCutoverPolicy.candidate, code != nil, !payModel.busy {
                switchToWallet()
                selectedTab = .chats
                showingLinkInvite = chat.hasIdentity
            }
        }
        .onChange(of: chat.hasIdentity) { _, ready in
            if !SpyderMessengerCutoverPolicy.candidate, ready && chat.pendingInviteCode != nil, !payModel.busy { switchToWallet(); selectedTab = .chats; showingLinkInvite = true }
        }
    }

    private var notificationRoot: some View {
        shortcutRoot
        .task {
            openChatAfterNotificationIfNeeded()
            openWalletNotificationIfNeeded()
            openPassShortcut()
            if !SpyderMessengerCutoverPolicy.candidate, chat.pendingInviteCode != nil {
                selectedTab = .chats
                showingLinkInvite = chat.hasIdentity
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spyderChatOpenRequested)) { _ in
            openChatAfterNotificationIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spyderWalletPushOpenRequested)) { _ in
            openWalletNotificationIfNeeded()
        }
    }

    private var platformRoot: some View {
        notificationRoot
        .onChange(of: selectedTab) { _, tab in if tab != .vault { passRequest = nil; passStore.lock() }; openRequestedCards() }
        .onChange(of: payModel.connected) { _, _ in openRequestedCards() }
        .onChange(of: payModel.busy) { _, busy in
            openRequestedCards()
            if !busy && !payModel.busy && scenePhase == .active {
                openChatAfterNotificationIfNeeded(); openWalletNotificationIfNeeded(); openPassShortcut()
                if !SpyderMessengerCutoverPolicy.candidate, chat.pendingInviteCode != nil, chat.hasIdentity, platform == .pay {
                    switchToWallet(); selectedTab = .chats; showingLinkInvite = true
                }
            }
        }
        .onChange(of: requestedCards) { _, _ in openRequestedCards() }
    }

    var body: some View {
        platformRoot
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { requestedCards = false; payModel.lock(); passStore.lock() }
            else if phase == .active { openRequestedCards() }
        }
        .onOpenURL { url in
            guard SpyderPaySandboxLink.invoiceID(url.absoluteString) != nil, !payModel.busy, !payModel.merchantMode, presented == nil, !showingLinkInvite else { return }
            switchToPay(); if platform == .pay { payModel.acceptIncomingPayLink(url.absoluteString) }
        }
        .onDisappear { payModel.lock(); passStore.lock() }
        .background(WalletTheme.canvas.ignoresSafeArea())
    }

    private func openPassShortcut() {
        // Never dismiss an active transfer or other financial workflow to service a shortcut.
        guard presented == nil, !showingLinkInvite, !payModel.busy, let request = passRouter.take() else { return }
        switchToWallet()
        menuPresented = false; passRequest = request; selectedTab = .vault
    }

    private func queueChatRoute(_ contact: WalletContact) {
        pendingChatRoute = contact
        pendingChatOwner = chat.activePersonaID
        pendingChatServer = SpyderChatEndpoint.normalized(chat.serverAddress)
    }

    private func openPendingChatRoute() {
        guard !SpyderMessengerCutoverPolicy.candidate, let contact = pendingChatRoute else { return }
        let owner = pendingChatOwner, server = pendingChatServer
        pendingChatRoute = nil; pendingChatOwner = nil; pendingChatServer = nil
        guard owner != nil, owner == chat.activePersonaID,
              server == SpyderChatEndpoint.normalized(chat.serverAddress) else { return }
        selectedTab = .chats
        networkPath = [.chat(contact)]
    }

    private func openRequestedCards() {
        guard requestedCards, platform == .pay,
              scenePhase == .active, payModel.connected, !payModel.busy else { return }
        requestedCards = false
        payModel.open(.card)
    }

    private var walletNavigation: some View {
        NavigationStack(path: $walletPath) {
            WalletHomeView(onAction: { action in
                sendChain = nil; presented = action
            }, onActivity: {
                walletPath.append(.activity)
            }, onAsset: { chain in
                walletPath.append(.asset(chain))
            }, onCards: { switchToPay(cards: true) }, isActive: selectedTab == .wallet && walletPath.isEmpty)
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SpyderRootHeader(title: "Кошелёк") }
                ToolbarItem(placement: .topBarTrailing) { SpyderRootMark(dockTarget: selectedTab == .wallet && walletPath.isEmpty) }
            }
            .navigationDestination(for: SpyderWalletPage.self) { destination in
                walletDestination(destination)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @ViewBuilder private var networkNavigation: some View {
        if SpyderMessengerCutoverPolicy.candidate {
            SpyderCandidateChatsRoot(isActive: selectedTab == .chats && presented == nil && !showingLinkInvite, onRootAvailability: { chatsRootAvailable = $0 })
        } else { legacyNetworkNavigation }
    }
    private var legacyNetworkNavigation: some View {
        NavigationStack(path: $networkPath) {
            ChatsHomeView(onOpen: { person in
                networkPath.append(.chat(person))
            }, onAdd: {
                showingLinkInvite = true
            }, onTouch: {
                presented = .touch
            }, isActive: selectedTab == .chats && networkPath.isEmpty && presented == nil && !showingLinkInvite, onRootAvailability: { chatsRootAvailable = $0 })
            .navigationDestination(for: SpyderNetworkPage.self) { destination in
                networkDestination(destination)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @ViewBuilder
    private func walletDestination(_ destination: SpyderWalletPage) -> some View {
        switch destination {
        case .center:
            SpyderWalletProfilePage(
                onAccounts: { walletPath.append(.accounts) },
                onSecurity: { walletPath.append(.security) },
                onAddressBook: { walletPath.append(.addressBook) },
                onActivity: { walletPath.append(.activity) },
                onSettings: { walletPath.append(.settings) },
                onReceive: { sendChain = nil; presented = .receive }
            )
        case .accounts:
            WalletAccountsView(embedded: true)
        case .security:
            WalletSecurityCenterView()
        case .addressBook:
            WalletAddressBookView()
        case .settings:
            WalletSettingsView()
        case .activity:
            WalletActivityView(onBack: { if !walletPath.isEmpty { walletPath.removeLast() } })
        case .notification(let id):
            SpyderWalletPushEventView(eventID: id)
        case .asset(let chain):
            WalletAssetDetailView(chain: chain, onSend: { target in
                sendChain = target
                presented = .send
            }, onReceive: {
                sendChain = chain
                presented = .receive
            })
        }
    }

    @ViewBuilder
    private func networkDestination(_ destination: SpyderNetworkPage) -> some View {
        switch destination {
        case .identity:
            SpyderIdentityHubView()
        case .chat(let contact):
            SpyderConversationSession(contact: contact, ownerPersonaID: chat.activePersonaID, onBack: {
                if !networkPath.isEmpty { networkPath.removeLast() }
            }, onAction: { action in
                selectedContact = contact
                if action == .profile {
                    selectedTab = .identity
                } else {
                    presented = action
                }
            }, onOpenActivity: {
                // Explicitly switch to the financial history when requested by Terminal.
                selectedTab = .wallet
                walletPath.append(.activity)
            })
        case .contact(let contact):
            SpyderContactProfilePage(contact: contact, onOpenChat: {
                if !networkPath.isEmpty { networkPath.removeLast() }
            }, onBlocked: {
                networkPath.removeAll()
            })
        }
    }

    private func openWalletNotificationIfNeeded() {
        guard !payModel.busy, let id = UserDefaults.standard.string(forKey: "spyder.wallet.push.open.pending"), UUID(uuidString: id) != nil else { return }
        switchToWallet()
        UserDefaults.standard.removeObject(forKey: "spyder.wallet.push.open.pending")
        selectedTab = .wallet
        presented = nil
        showingLinkInvite = false
        walletPath = [.notification(id)]
    }

    private func openChatAfterNotificationIfNeeded() {
        guard !payModel.busy, UserDefaults.standard.bool(forKey: "spyder.chat.push.open.pending") else { return }
        switchToWallet()
        UserDefaults.standard.set(false, forKey: "spyder.chat.push.open.pending")
        selectedTab = .chats
        // Keep the Network path if the person was already reading a conversation.
    }

    @ViewBuilder
    private func modalView(_ modal: WalletModal) -> some View {
        switch modal {
        case .send:
            if let sendChain, sendChain != .ethereum {
                WalletNativeTransferView(kind: sendChain == .bitcoin ? .btc : .sol)
            } else {
                WalletSendFlowView(preselected: sendChain)
            }
        case .request:
            WalletTransferView(isRequest: true, contact: selectedContact)
        case .devnetTransfer:
            WalletTransferView(isRequest: false, contact: selectedContact)
        case .receive:
            WalletReceiveView(preselected: sendChain ?? .ethereum)
                .presentationDetents([.medium, .large])
        case .touch:
            WalletTouchView(onConnect: { contact in
                presented = nil
                selectedTab = .chats
                networkPath.append(.chat(contact))
            })
        case .profile:
            SpyderIdentityHubView() // Legacy external action fallback.
        case .accounts:
            WalletAccountsView()
        case .security:
            WalletSecurityCenterView()
        case .addressBook:
            WalletAddressBookView()
        }
    }

}
