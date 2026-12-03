import SwiftUI

@main
struct ConsoleApp: App {
    @UIApplicationDelegateAdaptor(SpyderPushAppDelegate.self) private var pushDelegate
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = "ru"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SpyderMotionKeys.accent) private var signalAccent = SpyderSignalAccent.red.rawValue
    @AppStorage(SpyderMotionKeys.launch) private var launchAnimation = SpyderLaunchMotion.particles.rawValue
    @AppStorage(SpyderMotionKeys.enabled) private var motionEnabled = true
    @AppStorage(SpyderMotionKeys.launchEveryTime) private var launchEveryTime = false
    @AppStorage(SpyderMotionKeys.introSeen) private var introSeen = false
    @State private var showingBrand = false
    @StateObject private var walletAccess = WalletAccess()
    @StateObject private var walletChains = WalletChainStore()
    @StateObject private var publicAssets = WalletPublicAssetsStore()
    @StateObject private var marketData = WalletMarketStore()
    @StateObject private var liveMarket = WalletLiveMarketStore()
    @StateObject private var transfers = WalletUSDTTransferStore()
    @StateObject private var walletHistory = WalletActivityStore()
    @StateObject private var addressBook = WalletAddressBookStore()
    @StateObject private var spyderChat = SpyderChatStore()
    @StateObject private var walletPush = SpyderWalletPushStore()
    @StateObject private var legacyChat = LegacyConsoleChatStore()
    @StateObject private var spiderDevnet = SpiderDevnetStore()
    @Environment(\.scenePhase) private var scenePhase

    private var preferredScheme: ColorScheme? {
        (WalletAppearance(rawValue: appearance) ?? .system).colorScheme
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if !walletAccess.hasWallet || walletAccess.finishingSetup { WalletOnboardingView() }
                    else if !walletAccess.unlocked { WalletUnlockView() }
                    else { WalletRootView() }
                }
                .environmentObject(walletAccess)
                .environmentObject(walletChains)
                .environmentObject(publicAssets)
                .environmentObject(marketData)
                .environmentObject(liveMarket)
                .environmentObject(walletHistory)
                .environmentObject(addressBook)
                .environmentObject(transfers)
                .environmentObject(spyderChat)
                .environmentObject(walletPush)
                .environmentObject(legacyChat)
                .environmentObject(spiderDevnet)
                .opacity(showingBrand ? 0 : 1)
                if showingBrand {
                    SpyderBrandHandoff(
                        motion: SpyderLaunchMotion(rawValue: launchAnimation) ?? .particles,
                        accent: SpyderSignalAccent(rawValue: signalAccent) ?? .red,
                        onSkip: { showingBrand = false }
                    )
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await liveMarket.run()
            }
            .task(id: "transfers-\(scenePhase == .active)-\(walletAccess.sessionReady)-\(walletAccess.unlocked)-\(walletAccess.activeWalletID)") {
                guard scenePhase == .active, walletAccess.sessionReady, walletAccess.unlocked else { return }
                while !Task.isCancelled {
                    await transfers.refresh(walletID: walletAccess.activeWalletID)
                    guard !Task.isCancelled, scenePhase == .active, walletAccess.sessionReady, walletAccess.unlocked else { return }
                    await transfers.announce(chat: spyderChat)
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
            .task(id: "spd-\(scenePhase == .active)-\(walletAccess.sessionReady)-\(walletAccess.unlocked)-\(walletAccess.activeWalletID)") {
                guard scenePhase == .active, walletAccess.sessionReady, walletAccess.unlocked else { return }
                spiderDevnet.selectAccount(walletAccess.activeWalletID)
                while !Task.isCancelled {
                    if spiderDevnet.address != nil, spiderDevnet.hasConfiguration { await spiderDevnet.refresh() }
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
            .onReceive(marketData.$quotes) { quotes in
                publicAssets.applyMarketQuotes(quotes)
            }
            .onOpenURL { url in
                if let code = SpyderInviteLink.code(from: url.absoluteString) {
                    spyderChat.pendingInviteCode = code
                }
            }
            .preferredColorScheme(preferredScheme)
            .environment(\.locale, Locale(identifier: language))
            .tint(WalletTheme.ink)
            .task(id: walletAccess.sessionReady && walletAccess.unlocked) {
                guard walletAccess.sessionReady, walletAccess.unlocked else { return }
                // Resolve the public endpoint and refresh identity when the app starts.
                await spyderChat.refresh()
                if walletPush.revokePending { await walletPush.sync() }
                if (spyderChat.pushEnabled && spyderChat.hasIdentity) || walletPush.needsToken {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .spyderChatDeviceToken)) { notification in
                guard walletAccess.sessionReady, walletAccess.unlocked else { return }
                if let token = notification.userInfo?["token"] as? Data {
                    Task { await spyderChat.registerPushToken(token) }
                    Task { await walletPush.receiveToken(token) }
                } else if let failure = notification.userInfo?["error"] as? String {
                    spyderChat.reportPushFailure(failure)
                    walletPush.reportFailure(failure)
                }
            }
            .onChange(of: walletAccess.activeWalletID) { _, id in
                transfers.cancelAuthorization()
                guard walletAccess.sessionReady else { return }
                publicAssets.resetForAccountChange()
                walletHistory.clear()
                walletChains.selectAccount(id)
                spiderDevnet.selectAccount(id)
                addressBook.selectWallet(id)
            }
            .onChange(of: walletAccess.sessionReady) { _, ready in
                guard ready else { return }
                let id = walletAccess.activeWalletID
                walletChains.selectAccount(id)
                spiderDevnet.selectAccount(id)
                addressBook.selectWallet(id)
            }
            .onChange(of: walletAccess.unlocked) { _, unlocked in
                if !unlocked {
                    walletChains.clear()
                    publicAssets.resetForAccountChange()
                    walletHistory.clear()
                    spiderDevnet.clear()
                }
                if !unlocked { walletPush.clearEvents() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    walletAccess.resumeAfterBackground()
                    if walletAccess.sessionReady && walletAccess.unlocked {
                        Task { await spyderChat.refresh() }
                        if walletPush.revokePending { Task { await walletPush.sync() } }
                        if (spyderChat.pushEnabled && spyderChat.hasIdentity) || walletPush.needsToken {
                            UIApplication.shared.registerForRemoteNotifications()
                        }
                    }
                }
                if phase == .background {
                    liveMarket.stop()
                    transfers.cancelAuthorization()
                    walletAccess.suspendForBackground()
                    walletChains.clear()
                    publicAssets.resetForAccountChange()
                    walletHistory.clear()
                    spyderChat.clearDecryptedCache()
                    spiderDevnet.clear()
                }
            }
            .overlay {
                if scenePhase != .active {
                    Color("SpyderLaunchCanvas").ignoresSafeArea()
                }
            }
            .task {
                guard showingBrand else { return }
                let animation = SpyderLaunchMotion(rawValue: launchAnimation) ?? .particles
                let shouldPlay = motionEnabled && !reduceMotion && animation != .simple
                    && (launchEveryTime || !introSeen)
                guard shouldPlay else { showingBrand = false; return }
                introSeen = true
                try? await Task.sleep(nanoseconds: UInt64(animation.duration * 1_000_000_000))
                guard !Task.isCancelled, showingBrand else { return }
                withAnimation(.easeInOut(duration: 0.18)) { showingBrand = false }
            }
        }
    }
}
