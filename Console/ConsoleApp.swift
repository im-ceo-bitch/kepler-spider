import SwiftUI
import NativeSplashKit

@main
struct ConsoleApp: App {
    @UIApplicationDelegateAdaptor(SpyderPushAppDelegate.self) private var pushDelegate
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var genesisPending = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(SpyderMotionKeys.accent) private var signalAccent = SpyderSignalAccent.red.rawValue
    @AppStorage(SpyderMotionKeys.enabled) private var motionEnabled = true
    @AppStorage(SpyderMotionKeys.introSeen) private var introSeen = false
    @State private var showingBrand = false
    // Fixed for this process launch: do not remount the wallet or replay the splash
    // when authentication, settings or scenePhase changes.
    @State private var startupMotion: SpyderLaunchMotion?
    @State private var externalInvite: SpyderPendingIdentityInvite?

    init() {
        PassTemporaryMedia.cleanStale()
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "spyder.wallet.language") == nil { defaults.set(SpiderGenesisPolicy.systemLanguage, forKey: "spyder.wallet.language") }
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
    @StateObject private var spyderChat = SpyderChatStore()
    @Environment(\.scenePhase) private var scenePhase

    private var preferredScheme: ColorScheme? {
        (WalletAppearance(rawValue: appearance) ?? .system).colorScheme
    }

    private var safeRoute: some View {
        Group {
            switch WalletSessionPolicy.route(hasWallet: walletAccess.hasWallet, unlocked: walletAccess.unlocked, finishingSetup: walletAccess.finishingSetup) {
            case .onboarding: WalletOnboardingView()
            case .unlock: WalletUnlockView()
            case .home:
#if SPYDER_MESSENGER_V2
                if let ticket = walletAccess.identityTicket, genesisPending == ticket.rootAccountID {
                    SpiderGenesisView(ticket: ticket).id(ticket.rootAccountID)
                } else if !genesisPending.isEmpty {
                    Text(sidText("Не удалось подтвердить локальный Spider ID. Перезапусти приложение или обратись в поддержку.", "Could not verify your local Spider ID. Restart the app or contact support."))
                        .padding(WalletTheme.pageInset)
                } else { SpyderIdentityOnlyRootView(externalInvite: $externalInvite) }
#else
                SpyderIdentityOnlyRootView(externalInvite: $externalInvite)
#endif
            }
        }
        .environmentObject(walletAccess)
        .environmentObject(spyderChat)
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
            .preferredColorScheme(preferredScheme)
            .environment(\.locale, Locale(identifier: language))
            .tint(WalletTheme.ink)
            .onOpenURL { url in
                guard let invite = SpyderIdentityInvite.parse(url.absoluteString) else { return }
                externalInvite = SpyderPendingIdentityInvite(invite: invite)
            }
#if SPYDER_MESSENGER_V2
            .task(id: SpyderMessengerStartupRequest(ticket: scenePhase != .background && genesisPending.isEmpty ? walletAccess.identityTicket : nil, retry: spyderChat.candidateStartupAttempt)) {
                guard scenePhase != .background, genesisPending.isEmpty, let ticket = walletAccess.identityTicket else { return }
                spyderChat.beginCandidateStartup()
                do {
                    if let provider = SpyderMessengerCandidateRegistry.provider {
                        let profile = try await provider.profile()
                        guard profile.id == ticket.identityID else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                    } else {
                        try await SpyderMessengerStartup.activate(wallet: walletAccess, ticket: ticket, active: { scenePhase != .background })
                    }
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    spyderChat.resumeDecryption()
                    await spyderChat.refresh()
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    if !spyderChat.candidateReady { SpyderMessengerCandidateRegistry.lock() }
                    spyderChat.finishCandidateStartup(failed: !spyderChat.candidateReady)
                } catch {
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                    spyderChat.finishCandidateStartup(failed: true)
                }
            }
#endif
            .onReceive(NotificationCenter.default.publisher(for: .spyderChatDeviceToken)) { notice in
                if let token = notice.userInfo?["token"] as? Data {
                    Task { await spyderChat.registerPushToken(token) }
                } else if let error = notice.userInfo?["error"] as? String {
                    spyderChat.reportPushFailure(error)
                }
            }
#if SPYDER_MESSENGER_V2
            // One app-wide inbox stream, even when Pass or ID is selected.
            // Only a verified, unlocked foreground session can consume it.
            .task(id: "native-inbox-\(scenePhase == .active)-\(spyderChat.candidateMessageEpoch ?? -1)-\(walletAccess.identitySessionEpoch)") {
                guard scenePhase == .active, let ticket = walletAccess.identityTicket,
                      spyderChat.candidateReady else { return }
                for await _ in spyderChat.candidateChanges() {
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), spyderChat.candidateReady else { return }
                    await spyderChat.refresh()
                }
            }
            .task(id: "native-presence-\(scenePhase == .active)-\(spyderChat.candidateMessageEpoch ?? -1)-\(walletAccess.identitySessionEpoch)") {
                guard scenePhase == .active, let ticket = walletAccess.identityTicket, spyderChat.candidateReady else { return }
                while !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), spyderChat.candidateReady {
                    (SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend)?.retryKnownContacts()
                    await spyderChat.updatePresence(active: true)
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                }
            }
            .task(id: "native-retry-\(scenePhase == .active)-\(walletAccess.identitySessionEpoch)-\(genesisPending.isEmpty)") {
                guard scenePhase == .active, genesisPending.isEmpty, let ticket = walletAccess.identityTicket else { return }
                // Bounded retry after a startup/refresh failure. Never reopen a locked session.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    guard !Task.isCancelled, genesisPending.isEmpty,
                          walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active) else { return }
                    if !spyderChat.candidateReady { spyderChat.requestCandidateRestart() }
                }
            }
            .task(id: scenePhase == .active) {
                guard scenePhase == .active else { return }
                await spyderChat.resumeCandidatePushRegistration()
            }
#endif
            .onChange(of: walletAccess.unlocked) { _, unlocked in
                if !unlocked {
                    externalInvite = nil
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { walletAccess.resumeAfterBackground() }
                if phase == .background {
                    externalInvite = nil
                    walletAccess.suspendForBackground()
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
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
