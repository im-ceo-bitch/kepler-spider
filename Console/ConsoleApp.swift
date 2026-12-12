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
                SpyderIdentityOnlyRootView()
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
#if SPYDER_MESSENGER_V2
            .task(id: SpyderMessengerStartupRequest(ticket: scenePhase != .background ? walletAccess.identityTicket : nil, retry: spyderChat.candidateStartupAttempt)) {
                guard scenePhase != .background, let ticket = walletAccess.identityTicket else { return }
                SpyderMessengerCandidateRegistry.lock()
                spyderChat.beginCandidateStartup()
                do {
                    try await SpyderMessengerStartup.activate(wallet: walletAccess, ticket: ticket, active: { scenePhase != .background })
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    spyderChat.resumeDecryption()
                    await spyderChat.refresh()
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    spyderChat.finishCandidateStartup(failed: !spyderChat.candidateReady)
                } catch {
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase != .background) else { return }
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                    spyderChat.finishCandidateStartup(failed: true)
                }
            }
#endif
            .onChange(of: walletAccess.unlocked) { _, unlocked in
                if !unlocked {
                    SpyderMessengerCandidateRegistry.lock()
                    spyderChat.clearDecryptedCache()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { walletAccess.resumeAfterBackground() }
                if phase == .background {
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
