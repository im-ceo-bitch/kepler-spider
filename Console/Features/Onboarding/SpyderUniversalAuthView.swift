#if SPYDER_MESSENGER_V2
import SwiftUI
import AuthenticationServices
import CryptoKit
import Security
import SpyderCore
import UIKit

extension SpyderBrowserAuthMethod {
    var title: String {
        switch self {
        case .apple: return sidText("Продолжить с Apple", "Continue with Apple")
        case .google: return sidText("Продолжить с Google", "Continue with Google")
        case .email: return sidText("Продолжить с Email", "Continue with Email")
        case .passkey: return sidText("Войти с Passkey", "Sign in with a passkey")
        }
    }
    var symbol: String {
        switch self {
        case .apple: return "apple.logo"
        case .google: return "person.crop.circle"
        case .email: return "envelope"
        case .passkey: return "person.badge.key"
        }
    }
}

private func authNotice(_ error: Error) -> String {
    switch error as? SpyderBrowserAuthError {
    case .cancelled: return sidText("Вход отменён. Можно повторить.", "Sign-in cancelled. You can try again.")
    case .expired: return sidText("Время входа истекло. Начни заново.", "Sign-in expired. Start again.")
    case .rateLimited: return sidText("Слишком много попыток. Попробуй позже.", "Too many attempts. Try again later.")
    case .unavailable: return sidText("Сервис входа ещё недоступен.", "The sign-in service is not available yet.")
    case .rejected: return sidText("Не удалось подтвердить вход. Проверь выбранный аккаунт.", "Sign-in was not confirmed. Check the selected account.")
    default:
        return sidText("Не удалось завершить вход. Проверь сеть и повтори. Локальные ключи не изменены.", "Could not complete sign-in. Check the network and try again. Local keys are unchanged.")
    }
}

@MainActor private final class SpyderBrowserAuthModel: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    enum Result: Equatable { case draft, linked }
    @Published private(set) var busy = false
    @Published private(set) var result: Result?
    @Published private(set) var status = ""
    private var browser: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    private var exchangeTask: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var transport: SpyderUniversalAuthTransport?
    private var grant: SpyderBrowserServiceGrant?
    private var generation = UUID()

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // start() refuses presentation without an unambiguous foreground window.
        anchor ?? ASPresentationAnchor()
    }

    private func random() throws -> String {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, raw.count, base)
        }
        guard status == errSecSuccess else { throw SpyderBrowserAuthError.unavailable }
        return base64URL(bytes)
    }
    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    func clear() {
        generation = UUID()
        browser?.cancel(); browser = nil; anchor = nil
        exchangeTask?.cancel(); exchangeTask = nil
        timer?.cancel(); timer = nil
        transport?.cancel(); transport = nil
        grant = nil; result = nil; busy = false
    }

    func start(method: SpyderBrowserAuthMethod, allowed: @escaping () -> Bool) {
        guard !busy, result == nil, allowed(),
              SpyderUniversalAuthConfiguration.methods.contains(method) else {
            status = authNotice(SpyderBrowserAuthError.unavailable); return
        }
        clear(); status = ""
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }.flatMap { $0.windows }.filter { $0.isKeyWindow }
        guard windows.count == 1, let window = windows.first else {
            status = authNotice(SpyderBrowserAuthError.unavailable); return
        }
        do {
            let state = try random(), verifier = try random()
            let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            let url = try SpyderBrowserAuthPolicy.authorizeURL(method: method, state: state, challenge: challenge)
            let started = Date(), attempt = generation
            anchor = window; busy = true
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "spyder") { [weak self] callback, error in
                Task { @MainActor in
                    guard let self, self.generation == attempt else { return }
                    self.browser = nil; self.anchor = nil
                    do {
                        guard allowed(), error == nil, let callback else { throw SpyderBrowserAuthError.cancelled }
                        let code = try SpyderBrowserAuthPolicy.code(from: callback, state: state, started: started, now: Date())
                        let request = SpyderBrowserExchange(method: method, code: code, code_verifier: verifier, state: state)
                        self.complete(request, started: started, attempt: attempt, allowed: allowed)
                    } catch { self.clear(); self.status = authNotice(error) }
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = true
            browser = session
            guard session.start() else { clear(); status = authNotice(SpyderBrowserAuthError.unavailable); return }
            timer = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                guard let self, self.generation == attempt else { return }
                self.clear(); self.status = authNotice(SpyderBrowserAuthError.expired)
            }
        } catch { clear(); status = authNotice(error) }
    }

    private func complete(_ request: SpyderBrowserExchange, started: Date, attempt: UUID, allowed: @escaping () -> Bool) {
        let client = SpyderUniversalAuthTransport(); transport = client
        exchangeTask = Task { @MainActor [weak self] in
            do {
                let grant = try await client.browserExchange(request)
                guard let self, self.generation == attempt, !Task.isCancelled, allowed() else { return }
                let elapsed = Date().timeIntervalSince(started)
                guard elapsed >= 0, elapsed < SpyderBrowserAuthPolicy.lifetime else { throw SpyderBrowserAuthError.expired }
                let now = try UniversalDeviceLoginChallenge.nowMS()
                try grant.validate(expected: request, now: now)
                self.grant = grant; self.result = grant.kind == .linked ? .linked : .draft
                self.busy = false; self.status = ""
                self.timer?.cancel()
                self.timer = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(Int64(grant.expires_ms - now))) } catch { return }
                    guard let self, self.generation == attempt else { return }
                    self.clear(); self.status = authNotice(SpyderBrowserAuthError.expired)
                }
            } catch {
                guard let self, self.generation == attempt else { return }
                self.clear(); self.status = authNotice(error)
            }
        }
    }

    // Explicit exit clears the credential before the best-effort revocation.
    func end() {
        let token = grant?.access_token
        clear()
        guard let token else { return }
        let attempt = generation
        busy = true
        let client = SpyderUniversalAuthTransport(); transport = client
        exchangeTask = Task { @MainActor [weak self] in
            do {
                try await client.logout(token: token)
                guard let self, self.generation == attempt else { return }
                self.clear(); self.status = sidText("Сеанс завершён.", "Session ended.")
            } catch {
                guard let self, self.generation == attempt else { return }
                self.clear(); self.status = sidText("Сеанс закрыт на устройстве. Серверный отзыв не подтверждён; срок действия ограничен.", "Session cleared on this device. Server revocation was not confirmed; the grant is short-lived.")
            }
        }
    }
}

/// Website credentials can establish a narrow service session ONLY. They do
/// not invoke WalletAccess, enroll a device or create a new identity.
@MainActor struct SpyderBrowserAuthView: View {
    let method: SpyderBrowserAuthMethod
    let termsAccepted: Bool
    let onRecovery: () -> Void
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = SpyderBrowserAuthModel()
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: method.symbol).font(.largeTitle).foregroundStyle(WalletTheme.ink)
                        .frame(width: 64, height: 64).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 19))
                        .accessibilityHidden(true)
                    Text(method.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(sidText("Вход через id.spyder.ac. Этот способ не раскрывает приватные ключи и сам по себе не восстанавливает защищённое хранилище и переписку.", "Sign in through id.spyder.ac. This method does not expose private keys or restore the secure vault and messages by itself."))
                        .foregroundStyle(WalletTheme.secondary)
                    if let result = model.result {
                        WalletCard {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(sidText("Веб-сеанс подтверждён", "Web session confirmed"), systemImage: "checkmark.circle")
                                    .font(.headline)
                                Text(result == .linked
                                     ? sidText("Сервис нашёл связанный ID. Для доступа к защищённым данным необходимо восстановить ключи существующего ID.", "The service found a linked ID. Restore the existing ID keys to access protected data.")
                                     : sidText("Это сеанс сервиса, а не зарегистрированный ID в блокчейне. Привязка личности ещё не завершена.", "This is a service session, not an on-chain ID. Identity enrollment is not complete."))
                                    .font(.subheadline)
                            }
                        }
                        Button(sidText("Завершить веб-сеанс", "End web session")) { model.end() }
                            .buttonStyle(SpyderActionButtonStyle(.secondary))
                    } else if model.busy {
                        ProgressView(sidText("Ожидаем завершения входа…", "Waiting for sign-in…"))
                        Button(sidText("Отменить", "Cancel")) { model.clear() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    } else if SpyderUniversalAuthConfiguration.methods.contains(method) {
                        Button(sidText("Открыть защищённый вход", "Open secure sign-in")) {
                            model.start(method: method, allowed: { termsAccepted && !access.hasWallet && phase != .background })
                        }.buttonStyle(SpyderActionButtonStyle()).disabled(!termsAccepted || access.hasWallet || phase != .active)
                    } else {
                        Label(sidText("Сейчас этот способ входа недоступен", "This sign-in method is not available yet"), systemImage: "clock")
                            .font(.headline)
                        Text(sidText("Можно создать ID на устройстве или восстановить ранее созданный ID.", "You can create an ID on this device or restore your existing ID."))
                            .foregroundStyle(WalletTheme.secondary)
                    }
                    if !model.status.isEmpty { Text(model.status).font(.footnote).accessibilityAddTraits(.updatesFrequently) }
                    Button(sidText("Восстановить существующий ID", "Restore existing ID")) {
                        model.clear(); onRecovery()
                    }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(model.busy)
                }.padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
            }.foregroundStyle(WalletTheme.ink).background(WalletTheme.canvas)
                .navigationTitle("Spyder ID").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { model.clear(); dismiss() } } }
        }
        .onDisappear { model.clear() }
        .onChange(of: phase) { _, next in if next == .background { model.clear() } }
        .onChange(of: access.hasWallet) { _, exists in if exists { model.clear(); dismiss() } }
    }
}

@MainActor private final class SpyderNativeWebAccess: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var connected = false
    @Published private(set) var status = ""
    private let coordinator = SpyderUniversalIdentityCoordinator()
    private var client: SpyderUniversalAuthTransport?
    private var job: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var grant: SpyderNativeServiceGrant?
    private var generation = UUID()

    func clear() {
        generation = UUID(); job?.cancel(); job = nil; expiry?.cancel(); expiry = nil
        client?.cancel(); client = nil; coordinator.cancel(); grant = nil
        busy = false; connected = false
    }
    func connect(wallet: WalletAccess, active: @escaping () -> Bool) {
        guard !busy, active(), wallet.identityTicket != nil, SpyderUniversalAuthConfiguration.nativeDeviceEnabled else { return }
        clear(); status = ""; busy = true
        let attempt = generation, transport = SpyderUniversalAuthTransport(); client = transport
        job = Task { @MainActor in
            do {
                let current: () -> Bool = { self.generation == attempt && !Task.isCancelled && active() }
                let request = try await coordinator.begin(wallet: wallet, active: current)
                guard current() else { return }
                let challenge = try await transport.challenge(request)
                let signed = try await coordinator.approve(challenge, wallet: wallet, active: current)
                guard current() else { return }
                let response = try await transport.exchange(signed.proof)
                guard current() else { return }
                try response.validateToken()
                try coordinator.acceptSession(response.session, wallet: wallet, active: current())
                let now = try UniversalDeviceLoginChallenge.nowMS()
                guard response.session.expires_ms > now else { throw SpyderBrowserAuthError.expired }
                grant = response; connected = true; busy = false
                expiry = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(Int64(response.session.expires_ms - now))) } catch { return }
                    guard generation == attempt else { return }
                    clear(); status = authNotice(SpyderBrowserAuthError.expired)
                }
            } catch {
                guard generation == attempt else { return }
                clear(); status = authNotice(error)
            }
        }
    }
    func disconnect() {
        let token = grant?.access_token
        clear()
        guard let token else { return }
        let attempt = generation, transport = SpyderUniversalAuthTransport(); client = transport
        busy = true
        job = Task { @MainActor in
            do {
                try await transport.logout(token: token)
                guard generation == attempt else { return }
                clear(); status = sidText("Сеанс завершён.", "Session ended.")
            } catch {
                guard generation == attempt else { return }
                clear(); status = sidText("Сеанс закрыт локально. Серверный отзыв не подтверждён.", "Session cleared locally. Server revocation was not confirmed.")
            }
        }
    }
}

@MainActor struct SpyderNativeWebAccessView: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = SpyderNativeWebAccess()
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(sidText("Один ID для сайта и приложения", "One ID for web and app")).font(.largeTitle.bold())
                Text(sidText("Подтверди уже зарегистрированное устройство для доступа к веб-сервисам Spyder. Фраза восстановления не отправляется.", "Confirm your registered device to access Spyder web services. The recovery phrase is never sent."))
                    .foregroundStyle(WalletTheme.secondary)
                if !SpyderUniversalAuthConfiguration.nativeDeviceEnabled {
                    Label(sidText("Интеграция с сайтом ещё не активирована", "Website integration is not enabled yet"), systemImage: "clock")
                } else if model.connected {
                    Label(sidText("Сеанс веб-сервиса подтверждён", "Web service session confirmed"), systemImage: "checkmark.circle")
                    Text(sidText("Сеанс ограничен профилем и пространствами. Защищённые данные и устройства не изменяются.", "The session is limited to profile and spaces. Protected data and devices are unchanged.")).font(.subheadline)
                    Button(sidText("Завершить сеанс", "End session")) { model.disconnect() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                } else if model.busy {
                    ProgressView(sidText("Проверяем устройство…", "Verifying device…"))
                    Button(sidText("Отменить", "Cancel")) { model.clear() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                } else {
                    Button(sidText("Подтвердить устройство", "Confirm device")) {
                        model.connect(wallet: access, active: { phase != .background })
                    }.buttonStyle(SpyderActionButtonStyle()).disabled(phase != .active || access.identityTicket == nil)
                }
                if !model.status.isEmpty { Text(model.status).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }.foregroundStyle(WalletTheme.ink).background(WalletTheme.canvas).navigationTitle("id.spyder.ac").navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.clear() }
        .onChange(of: phase) { _, next in if next == .background { model.clear() } }
        .onChange(of: access.identitySessionEpoch) { _, _ in model.clear() }
        .onChange(of: access.unlocked) { _, unlocked in if !unlocked { model.clear() } }
    }
}
#endif
