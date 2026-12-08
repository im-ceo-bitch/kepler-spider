import SwiftUI
import NativeSplashKit

@main
struct ConsoleApp: App {
    @UIApplicationDelegateAdaptor(SpyderPushAppDelegate.self) private var pushDelegate
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = "ru"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SpyderMotionKeys.accent) private var signalAccent = SpyderSignalAccent.red.rawValue
    @AppStorage(SpyderMotionKeys.enabled) private var motionEnabled = true
    @AppStorage(SpyderMotionKeys.introSeen) private var introSeen = false
    @State private var showingBrand = false
    // Fixed for this process launch: do not remount the wallet or replay the splash
    // when authentication, settings or scenePhase changes.
    @State private var startupMotion: SpyderLaunchMotion?
#if SPY_EXPERIMENTAL
    @State private var incomingSpy: SpyIncomingFile?
#endif

    init() {
        PassTemporaryMedia.cleanStale()
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: SpyderMotionKeys.nativeSplashMigrated) {
            // New requested default; retain an explicit no-animation or Eye choice.
            let previous = defaults.string(forKey: SpyderMotionKeys.launch)
            if previous == nil || previous == SpyderLaunchMotion.particles.rawValue {
                defaults.set(SpyderLaunchMotion.signature.rawValue, forKey: SpyderMotionKeys.launch)
            }
            defaults.set(true, forKey: SpyderMotionKeys.nativeSplashMigrated)
        }
        let choice = SpyderLaunchMotion(rawValue: defaults.string(forKey: SpyderMotionKeys.launch) ?? "") ?? .signature
        let enabled = defaults.object(forKey: SpyderMotionKeys.enabled) as? Bool ?? true
        let everyTime = defaults.object(forKey: SpyderMotionKeys.launchEveryTime) as? Bool ?? true
        let seenKey = choice == .signature ? SpyderMotionKeys.nativeSplashSeen : SpyderMotionKeys.introSeen
        let play = enabled && choice != .simple && (everyTime || !defaults.bool(forKey: seenKey))
        _startupMotion = State(initialValue: play ? choice : nil)
        _showingBrand = State(initialValue: play && choice != .signature)
        if play && choice == .signature { defaults.set(true, forKey: seenKey) }
    }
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

    private var safeRoute: some View {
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
    }

    @ViewBuilder private var launchRoot: some View {
        if startupMotion == .signature {
            // WalletAccess already selects a safe login/unlock/home route synchronously.
            // Never wait for or change authentication as part of this animation.
            SignatureHeaderDockHost(ready: true, aspectRatio: 1,
                                    background: WalletTheme.canvas, accessibilityLabel: "Spyder", maximumMarkWidth: 112) {
                SpyderSpiderLogo()
            } content: { safeRoute }
        } else {
            ZStack {
                safeRoute.opacity(showingBrand ? 0 : 1)
                    .allowsHitTesting(!showingBrand).accessibilityHidden(showingBrand)
                if showingBrand, let startupMotion {
                    SpyderBrandHandoff(motion: startupMotion,
                        accent: SpyderSignalAccent(rawValue: signalAccent) ?? .red,
                        onSkip: { showingBrand = false })
                    .transition(.opacity).zIndex(1)
                }
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            launchRoot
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
#if SPY_EXPERIMENTAL
                if url.isFileURL && url.pathExtension.lowercased() == "spy" {
                    incomingSpy = SpyIncomingFile(url: url)
                    return
                }
#endif
                if let code = SpyderInviteLink.code(from: url.absoluteString) {
                    spyderChat.pendingInviteCode = code
                }
            }
#if SPY_EXPERIMENTAL
            .sheet(item: $incomingSpy) { file in
                NavigationStack {
                    SpyFileView(incoming: file.url)
                        .environmentObject(walletAccess)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { incomingSpy = nil } } }
                }
            }
#endif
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
#if SPYDER_MESSENGER_V2
            .task(id: "messenger-\(scenePhase == .active)-\(walletAccess.sessionReady)-\(walletAccess.unlocked)-\(walletAccess.activeWalletID)") {
                guard scenePhase == .active, walletAccess.sessionReady, walletAccess.unlocked,
                      SpyderMessengerCandidateRegistry.provider == nil else { return }
                let account = walletAccess.activeWalletID
                do {
                    try await SpyderMessengerStartup.activate(wallet: walletAccess, account: account, active: { scenePhase == .active })
                    guard !Task.isCancelled, scenePhase == .active, walletAccess.unlocked, walletAccess.activeWalletID == account else { return }
                    await spyderChat.refresh()
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, scenePhase == .active, walletAccess.unlocked, walletAccess.activeWalletID == account else { return }
                    spyderChat.errorMessage = "Не удалось запустить новый движок сообщений. Проверь подключение и регистрацию Spyder ID."
                }
            }
#endif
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
                if SpyderMessengerCutoverPolicy.candidate {
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                }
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
                if !unlocked && SpyderMessengerCutoverPolicy.candidate {
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                }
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
                    if SpyderMessengerCutoverPolicy.candidate { SpyderMessengerCandidateRegistry.lock() }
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
                let animation = startupMotion ?? .simple
                let shouldPlay = motionEnabled && !reduceMotion && animation != .simple && animation != .signature
                guard shouldPlay else { showingBrand = false; return }
                introSeen = true
                try? await Task.sleep(nanoseconds: UInt64(animation.duration * 1_000_000_000))
                guard !Task.isCancelled, showingBrand else { return }
                withAnimation(.easeInOut(duration: 0.18)) { showingBrand = false }
            }
        }
    }
}
