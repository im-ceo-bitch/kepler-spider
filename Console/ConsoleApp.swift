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
            switch WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet,
                                             unlocked: walletAccess.unlocked,
                                             finishingSetup: walletAccess.finishingSetup) {
            case .onboarding: WalletOnboardingView()
            case .unlock: WalletUnlockView()
            case .home:
                if walletAccess.financialServiceEnabled { WalletRootView() }
                else { SpyderIdentityOnlyRootView() }
            }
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
            .task(id: "market-\(scenePhase == .active)-\(walletAccess.financialServiceReady)") {
                guard scenePhase == .active, walletAccess.financialServiceReady else { return }
                await liveMarket.run()
            }
            .task(id: "transfers-\(scenePhase == .active)-\(walletAccess.financialServiceReady)-\(walletAccess.unlocked)-\(walletAccess.activeWalletID)") {
                guard scenePhase == .active, walletAccess.financialServiceReady, walletAccess.unlocked else { return }
                while !Task.isCancelled {
                    await transfers.refresh(walletID: walletAccess.activeWalletID)
                    guard !Task.isCancelled, scenePhase == .active, walletAccess.financialServiceReady, walletAccess.unlocked else { return }
                    if !SpyderMessengerCutoverPolicy.candidate { await transfers.announce(chat: spyderChat) }
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
            .task(id: "spd-\(scenePhase == .active)-\(walletAccess.financialServiceReady)-\(walletAccess.unlocked)-\(walletAccess.activeWalletID)") {
                guard scenePhase == .active, walletAccess.financialServiceReady, walletAccess.unlocked else { return }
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
                if !SpyderMessengerCutoverPolicy.candidate, walletAccess.financialServiceReady, let code = SpyderInviteLink.code(from: url.absoluteString) {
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
            .task(id: walletAccess.financialServiceReady && walletAccess.unlocked) {
                guard walletAccess.financialServiceReady, walletAccess.unlocked else { return }
                // Resolve the public endpoint and refresh identity when the app starts.
                if !SpyderMessengerCutoverPolicy.candidate { await spyderChat.refresh() }
                if walletPush.revokePending { await walletPush.sync() }
                if (!SpyderMessengerCutoverPolicy.candidate && spyderChat.pushEnabled && spyderChat.hasIdentity) || walletPush.needsToken {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            }
#if SPYDER_MESSENGER_V2
            .task(id: SpyderMessengerStartupRequest(ticket: scenePhase == .active ? walletAccess.identityTicket : nil, retry: spyderChat.candidateStartupAttempt)) {
                if walletAccess.identityTicket == nil {
                    SpyderMessengerCandidateRegistry.lock(); spyderChat.clearDecryptedCache(); return
                }
                guard scenePhase == .active, let ticket = walletAccess.identityTicket,
                      walletAccess.isCurrentIdentity(ticket, active: true), !Task.isCancelled else { return }
                // A changed ticket invalidates a previous/pending provider before startup.
                // The task is keyed to the identity epoch, not financial selection.
                SpyderMessengerCandidateRegistry.lock()
                spyderChat.beginCandidateStartup()
                let attempt = spyderChat.candidateStartupAttempt
                do {
                    try await SpyderMessengerStartup.activate(wallet: walletAccess, ticket: ticket, active: { scenePhase == .active })
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active) else { return }
                    spyderChat.resumeDecryption()
                    await spyderChat.refresh()
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), attempt == spyderChat.candidateStartupAttempt else { return }
                    spyderChat.finishCandidateStartup(failed: !spyderChat.candidateReady)
                } catch {
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), attempt == spyderChat.candidateStartupAttempt else { return }
                    spyderChat.finishCandidateStartup(failed: true)
                }
            }
#endif
            .onReceive(NotificationCenter.default.publisher(for: .spyderChatDeviceToken)) { notification in
                guard walletAccess.financialServiceReady, walletAccess.unlocked else { return }
                if let token = notification.userInfo?["token"] as? Data {
                    if !SpyderMessengerCutoverPolicy.candidate { Task { await spyderChat.registerPushToken(token) } }
                    Task { await walletPush.receiveToken(token) }
                } else if let failure = notification.userInfo?["error"] as? String {
                    spyderChat.reportPushFailure(failure)
                    walletPush.reportFailure(failure)
                }
            }
            .onChange(of: walletAccess.activeWalletID) { _, id in
                transfers.cancelAuthorization()
                // A financial-account switch is not an identity change.
                guard walletAccess.financialServiceReady else { return }
                publicAssets.resetForAccountChange()
                walletHistory.clear()
                walletChains.selectAccount(id)
                spiderDevnet.selectAccount(id)
                addressBook.selectWallet(id)
            }
            .onChange(of: walletAccess.financialServiceReady) { _, ready in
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
                    walletAccess.refreshIdentityBinding()
                    if walletAccess.financialServiceReady && walletAccess.unlocked {
                        if !SpyderMessengerCutoverPolicy.candidate { Task { await spyderChat.refresh() } }
                        if walletPush.revokePending { Task { await walletPush.sync() } }
                        if (!SpyderMessengerCutoverPolicy.candidate && spyderChat.pushEnabled && spyderChat.hasIdentity) || walletPush.needsToken {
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
