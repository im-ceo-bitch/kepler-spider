import SwiftUI

@main
@MainActor struct ConsoleApp: App {
    @UIApplicationDelegateAdaptor(SpyderPushAppDelegate.self) private var pushDelegate
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var genesisPending = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var genesisDeferred = ""
    private let launchMark = SpyderLaunchMark()
    @State private var enrollment: SpyderEnrollmentRequest?
    @State private var externalInvite = SpyderLaunchInvitation()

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
            case .onboarding: WalletOnboardingView(enrollment: $enrollment)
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
                        SpiderGenesisView(ticket: ticket, enrollment: enrollment).id(ticket)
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

    // The same authenticated route stays mounted throughout the launch.
    // Only the existing decorative logo can animate. No full-screen handoff.
    @ViewBuilder private var invitationNotice: some View {
        if (!walletAccess.hasWallet || walletAccess.unlocked),
           externalInvite.issue != nil || externalInvite.waiting {
            let needsRegistration = walletAccess.sessionReady && !genesisPending.isEmpty && genesisDeferred == genesisPending
            let connected = genesisPending.isEmpty && !SpiderGenesisPolicy.registrationPending()
                && spyderChat.isCandidateReady(for: walletAccess.identityTicket)
            if !connected || externalInvite.held || externalInvite.issue != nil {
                SpyderInvitationNotice(invitation: $externalInvite, connected: connected, needsRegistration: needsRegistration)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            safeRoute
            .environment(\.spyderLaunchMark, launchMark)
            .safeAreaInset(edge: .top, spacing: 0) { invitationNotice }
            .spyderConcealWhenInactive()
            .preferredColorScheme(preferredScheme)
            .environment(\.locale, Locale(identifier: language))
            .tint(WalletTheme.ink)
            .onOpenURL { url in
                guard url.scheme?.lowercased() == "spyder", url.host?.lowercased() == "contact" else { return }
                launchMark.end()
                SpyderInboxWake.pending.clearTap()
                guard let invite = SpyderIdentityInvite.parse(url.absoluteString) else {
                    externalInvite.discard(.invalid)
                    return
                }
                externalInvite.receive(invite, ticket: walletAccess.identityTicket)
            }
            .task(id: externalInvite.expiresAt) {
                guard let expiry = externalInvite.expiresAt else { return }
                let remaining = min(600, max(0, expiry.timeIntervalSinceNow))
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                guard !Task.isCancelled, externalInvite.expiresAt == expiry else { return }
                externalInvite.discard(.expired)
            }
            .onChange(of: walletAccess.identitySessionEpoch) { _, _ in
                externalInvite.reconcile(ticket: walletAccess.identityTicket)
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
                    if !spyderChat.pathUnavailable {
                        (SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend)?.retryKnownContacts()
                        await spyderChat.updatePresence(active: true)
                    }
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
                    if spyderChat.pathUnavailable { continue }
                    if !spyderChat.isCandidateReady(for: ticket) { spyderChat.requestCandidateRestart() }
                    else if spyderChat.recoveryFailed {
                        spyderChat.requestNetworkRecovery(for: ticket)
                    }
                }
            }
            .task(id: scenePhase == .active ? desiredCandidateTicket : nil) {
                guard !Task.isCancelled else { return }
                guard scenePhase == .active, let ticket = desiredCandidateTicket,
                      walletAccess.isCurrentIdentity(ticket, active: true) else {
                    spyderChat.pausePushMaintenance()
                    return
                }
                spyderChat.synchronizeCandidateSession(ticket)
                await spyderChat.beginPushMaintenance(for: ticket)
            }
            .task(id: "mailbox-\(scenePhase == .active)-\(walletAccess.identitySessionEpoch)-\(spyderChat.candidateMessageEpoch ?? -1)-\(spyderChat.pathUnavailable)-\(genesisPending.isEmpty)") {
                guard !Task.isCancelled, scenePhase == .active, let ticket = desiredCandidateTicket else { return }
                spyderChat.consumeMailboxWake(for: ticket)
            }
            .task(id: "connectivity-\(scenePhase == .active)-\(walletAccess.identitySessionEpoch)-\(spyderChat.candidateMessageEpoch ?? -1)-\(genesisPending.isEmpty)-\(spyderChat.pathCheck)") {
                guard scenePhase == .active, let ticket = desiredCandidateTicket else { return }
                var changes = SpyderPathChanges()
                for await path in SpyderPathChanges.events() {
                    guard !Task.isCancelled, walletAccess.isCurrentIdentity(ticket, active: scenePhase == .active),
                          desiredCandidateTicket == ticket else { return }
                    spyderChat.updateNetworkPath(offline: path == .offline, for: ticket)
                    let ready = spyderChat.isCandidateReady(for: ticket)
                    if changes.observe(path, running: ready) {
                        spyderChat.requestNetworkRecovery(for: ticket, syncPush: true)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .spyderChatWakeRequested)) { _ in
                guard scenePhase == .active, let ticket = desiredCandidateTicket else { return }
                spyderChat.consumeMailboxWake(for: ticket)
            }
#endif
            .onChange(of: walletAccess.unlocked) { _, unlocked in
                if !unlocked {
                    enrollment?.cancel(); enrollment = nil
                    externalInvite.interrupt()
                    if spyderChat.usesCandidateEvents { spyderChat.synchronizeCandidateSession(nil) }
                    else {
                        SpyderMessengerCandidateRegistry.lock()
                        spyderChat.clearDecryptedCache()
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { walletAccess.resumeAfterBackground() }
                else if spyderChat.usesCandidateEvents {
                    spyderChat.pausePushMaintenance()
                    spyderChat.cancelNetworkRecovery()
                }
                if phase == .background {
                    launchMark.end()
                    enrollment?.cancel(); enrollment = nil
                    externalInvite.interrupt()
                    walletAccess.suspendForBackground()
                    if spyderChat.usesCandidateEvents { spyderChat.synchronizeCandidateSession(nil) }
                    else {
                        SpyderMessengerCandidateRegistry.lock()
                        spyderChat.clearDecryptedCache()
                    }
                }
            }
        }
    }
}
