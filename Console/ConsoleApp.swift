import SwiftUI
import NativeSplashKit

@main
struct ConsoleApp: App {
    @UIApplicationDelegateAdaptor(SpyderPushAppDelegate.self) private var pushDelegate
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var genesisPending = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var genesisDeferred = ""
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

    // Genesis and normal Messenger share one runtime owner. Only the normal
    // automatic startup task requires finished registration.
    private var authorizedCandidateTicket: SpyderIdentitySessionTicket? {
        scenePhase != .background ? walletAccess.identityTicket : nil
    }
    private var desiredCandidateTicket: SpyderIdentitySessionTicket? {
        scenePhase != .background && genesisPending.isEmpty && !SpiderGenesisPolicy.registrationPending() ? walletAccess.identityTicket : nil
    }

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
                let ticket = walletAccess.identityTicket
                let destination = genesisPending.isEmpty && SpiderGenesisPolicy.registrationPending()
                    ? SpiderGenesisPolicy.Destination.invalid
                    : SpiderGenesisPolicy.destination(pending: genesisPending, deferred: genesisDeferred, authorizedAccount: ticket?.rootAccountID)
                switch destination {
                case .genesis:
                    if let ticket, genesisPending == ticket.rootAccountID {
                        SpiderGenesisView(ticket: ticket).id(ticket.rootAccountID)
                    }
                case .localHome, .registeredHome:
                    SpyderIdentityOnlyRootView(externalInvite: $externalInvite)
                case .invalid:
                    Text(sidText("Не удалось подтвердить локальный Spider ID. Перезапусти приложение или обратись в поддержку.", "Could not verify your local Spider ID. Restart the app or contact support."))
                        .padding(WalletTheme.pageInset)
                }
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
            .onChange(of: authorizedCandidateTicket) { _, _ in
                spyderChat.synchronizeCandidateSession(authorizedCandidateTicket)
            }
            .task(id: SpyderMessengerStartupRequest(ticket: desiredCandidateTicket, retry: spyderChat.candidateStartupAttempt)) {
                guard !Task.isCancelled else { return }
                // nil during Genesis is not a request to close its verified
                // provider. Teardown follows authorization, not presentation.
                guard let ticket = desiredCandidateTicket else { return }
                let wallet = walletAccess
                guard let attempt = spyderChat.beginCandidateStartup(ticket: ticket, authorized: { [weak wallet] in
                    wallet?.isCurrentIdentity(ticket, active: true) == true
                }) else { return }
                let current: @MainActor () -> Bool = {
                    !Task.isCancelled && genesisPending.isEmpty && !SpiderGenesisPolicy.registrationPending() &&
                    walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) &&
                    spyderChat.ownsCandidateStartup(ticket, attempt: attempt)
                }
                do {
                    try await SpyderMessengerStartup.activate(wallet: walletAccess, ticket: ticket, active: current)
                    guard current() else { return }
                    guard spyderChat.resumeCandidateStartup(ticket: ticket, attempt: attempt) else {
                        throw SpyderMessengerCutoverPolicy.Failure.unavailable
                    }
                    await spyderChat.refresh()
                    guard current() else { return }
                    spyderChat.finishCandidateStartup(ticket: ticket, attempt: attempt, failed: !spyderChat.isCandidateReady(for: ticket))
                } catch {
                    guard current() else { return }
                    spyderChat.finishCandidateStartup(ticket: ticket, attempt: attempt, failed: true)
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
            .task(id: "native-inbox-\(genesisPending.isEmpty)-\(scenePhase == .active)-\(spyderChat.candidateMessageEpoch ?? -1)-\(walletAccess.identitySessionEpoch)") {
                guard scenePhase == .active, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(), let ticket = walletAccess.identityTicket,
                      spyderChat.isCandidateReady(for: ticket) else { return }
                for await _ in spyderChat.candidateChanges() {
                    guard !Task.isCancelled, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(), walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), spyderChat.isCandidateReady(for: ticket) else { return }
                    await spyderChat.refresh()
                }
            }
            .task(id: "native-presence-\(genesisPending.isEmpty)-\(scenePhase == .active)-\(spyderChat.candidateMessageEpoch ?? -1)-\(walletAccess.identitySessionEpoch)") {
                guard scenePhase == .active, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(), let ticket = walletAccess.identityTicket, spyderChat.isCandidateReady(for: ticket) else { return }
                while !Task.isCancelled, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(), walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active), spyderChat.isCandidateReady(for: ticket) {
                    (SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend)?.retryKnownContacts()
                    await spyderChat.updatePresence(active: true)
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                }
            }
            .task(id: "native-retry-\(scenePhase == .active)-\(walletAccess.identitySessionEpoch)-\(genesisPending.isEmpty)") {
                guard scenePhase == .active, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(), let ticket = walletAccess.identityTicket else { return }
                // Bounded retry after a startup/refresh failure. Never reopen a locked session.
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                    guard !Task.isCancelled, genesisPending.isEmpty, !SpiderGenesisPolicy.registrationPending(),
                          walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active) else { return }
                    if !spyderChat.isCandidateReady(for: ticket) { spyderChat.requestCandidateRestart() }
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
                    if spyderChat.usesCandidateEvents { spyderChat.synchronizeCandidateSession(nil) }
                    else {
                        SpyderMessengerCandidateRegistry.lock()
                        spyderChat.clearDecryptedCache()
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { walletAccess.resumeAfterBackground() }
                if phase == .background {
                    externalInvite = nil
                    walletAccess.suspendForBackground()
                    if spyderChat.usesCandidateEvents { spyderChat.synchronizeCandidateSession(nil) }
                    else {
                        SpyderMessengerCandidateRegistry.lock()
                        spyderChat.clearDecryptedCache()
                    }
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
