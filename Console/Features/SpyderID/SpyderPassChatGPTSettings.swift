import SwiftUI
import Security

@MainActor enum PassChatGPTKeychain {
    static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.spyder.wallet.pass.chatgpt.v1", kSecAttrAccount as String: "bridge-pair"]
    static func read() -> PassChatGPTConnection? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count <= 4096,
              let decoded = try? JSONDecoder().decode(PassChatGPTConnection.self, from: data),
              (try? decoded.endpoint()) != nil else { return nil }
        return decoded
    }
    static func save(_ connection: PassChatGPTConnection) throws {
        let data = try JSONEncoder().encode(connection)
        let attrs = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String: Any]
        let result = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if result == errSecItemNotFound {
            var q = query; attrs.forEach { q[$0.key] = $0.value }
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        } else if result != errSecSuccess { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
    }
    static func remove() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
    }
}

@MainActor private struct PassLegacyChatGPTSettingsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var connection: PassChatGPTConnection?
    @State private var selected = ""
    @State private var status: PassChatGPTStatus?
    @State private var errorCode: String?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var activeOperation: UUID?
    @State private var confirmDisconnect = false
    @State private var confirmForget = false
    let connectionOnly: Bool
    init(connectionOnly: Bool = false) { self.connectionOnly = connectionOnly }
    private var allowed: Bool { connectionOnly || store.unlocked }
    private let modelKey = "spyder.pass.chatgpt.selected.v1"
    var body: some View {
        Form {
            Section {
                Label("ChatGPT", systemImage: "bubble.left.and.bubble.right").font(.title2.weight(.semibold))
                Text(sidText("Подключение через OpenClaw на доверенном Mac. Содержимое сейфа не передаётся. В чат отправляется только безопасное описание или текст, который вы проверили.", "Connect through OpenClaw on a trusted Mac. Vault contents are not sent. Chat sends only safe descriptions or text you have reviewed.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            if connection == nil {
                Section {
                    Text(sidText("Сохранённого подключения OpenClaw нет. Используйте вход через ChatGPT.", "No saved OpenClaw connection. Use Sign in with ChatGPT.")).foregroundStyle(WalletTheme.secondary)
                }
            } else {
                Section(sidText("Аккаунт", "Account")) {
                    if let status {
                        Label(status.verified ? sidText("Модель проверена", "Model verified") : sidText("Подключение не подтверждено", "Connection not verified"), systemImage: status.verified ? "checkmark.circle" : "info.circle")
                        if let account = status.account { Text(account).font(.footnote).privacySensitive() }
                        if let code = status.officialDeviceCode {
                            Text(sidText("Введите этот код только на официальной странице OpenAI:", "Enter this code only on the official OpenAI page:"))
                            Text(code).font(.title2.monospaced()).textSelection(.enabled).privacySensitive()
                            if let url = URL(string: "https://auth.openai.com/codex/device") { Link(sidText("Открыть OpenAI", "Open OpenAI"), destination: url) }
                        }
                    }
                    if job != nil { HStack { ProgressView(); Text(sidText("Проверяем подключение…", "Checking connection…")) }; Button(sidText("Отменить", "Cancel"), action: stop) }
                    else {
                        Button(sidText("Подключить ChatGPT", "Connect ChatGPT")) { run(.start) }
                        Button(sidText("Проверить аккаунт", "Check account")) { run(.inspect) }
                        if status?.working == true { Button(sidText("Остановить операцию на Mac", "Stop Mac operation"), action: stopRemote) }
                    }
                }
                if let status, !status.models.isEmpty {
                    Section(sidText("Модель", "Model")) {
                        Picker(sidText("Модель", "Model"), selection: $selected) {
                            ForEach(status.models, id: \.self) { Text($0).tag($0) }
                        }.disabled(job != nil)
                        Button(sidText("Проверить модель", "Test model")) { run(.test, model: selected) }.disabled(job != nil || !status.models.contains(selected))
                    }
                }
                Section {
                    Button(sidText("Отключить аккаунт", "Disconnect account"), role: .destructive) { confirmDisconnect = true }.disabled(job != nil)
                    Button(sidText("Удалить подключение с устройства", "Forget this device pairing"), role: .destructive) { confirmForget = true }.disabled(job != nil)
                } footer: { Text(sidText("Удаление подключения на iPhone не отзывает ключ на Mac. Для отзыва используйте bridge.py revoke.", "Forgetting this pairing does not revoke it on the Mac. Use bridge.py revoke on the Mac.")) }
            }
            if let code = errorCode ?? (status?.state == "error" ? status?.code : nil) {
                Section(sidText("Диагностика", "Diagnostics")) { Text(explanation(code)); Text(code).font(.caption.monospaced()).foregroundStyle(WalletTheme.secondary) }
            }
        }
        .navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(sidText("Готово", "Done")) { dismiss() } } }
        .confirmationDialog(sidText("Отключить ChatGPT на Mac?", "Disconnect ChatGPT on the Mac?"), isPresented: $confirmDisconnect) { Button(sidText("Отключить", "Disconnect"), role: .destructive) { run(.disconnect) } }
        .confirmationDialog(sidText("Удалить пару с этого устройства?", "Forget this device pairing?"), isPresented: $confirmForget) { Button(sidText("Удалить", "Forget"), role: .destructive, action: forget) }
        .task { if allowed { connection = PassChatGPTKeychain.read(); selected = UserDefaults.standard.string(forKey: modelKey) ?? ""; if connection != nil { run(.status) } } }
        .onChange(of: store.unlocked) { _, open in if !open && !connectionOnly { suspend(); connection = nil; dismiss() } }
        .onChange(of: phase) { _, value in if value == .background { suspend() } else if value == .active, allowed, connection != nil, job == nil { run(.status) } }
        .onDisappear { suspend() }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func forget() {
        do { try PassChatGPTKeychain.remove(); store.setPassConnection(nil); connection = nil; status = nil; selected = ""; errorCode = nil; UserDefaults.standard.removeObject(forKey: modelKey) }
        catch { errorCode = "KEYCHAIN_FAILURE" }
    }
    private func run(_ action: PassChatGPTAction, model: String? = nil) {
        guard allowed, job == nil, let connection else { return }
        let client = PassChatGPTClient(connection: connection); let id = UUID(); generation = id
        let op: UUID? = action == .status ? nil : id; activeOperation = op; errorCode = nil
        job = Task { @MainActor in
            defer { if generation == id { job = nil; activeOperation = nil } }
            do {
                var value = try await client.request(action, model: model, operation: op)
                // Restore saved OAuth after bridge restart, without another login.
                var tracking = op
                if action == .status && value.state == "unknown" {
                    let next = UUID(); tracking = next; activeOperation = next; value = try await client.request(.inspect, operation: next)
                }
                if tracking == nil, let previous = value.operation { tracking = UUID(uuidString: previous); activeOperation = tracking }
                let deadline = Date().addingTimeInterval(930)
                while true {
                    guard !Task.isCancelled, generation == id, allowed else { return }
                    status = value
                    if !value.models.contains(selected) { selected = value.model ?? value.models.first ?? "" }
                    if !value.working { break }
                    guard Date() < deadline else { throw PassChatGPTError(code: "AUTH_TIMEOUT") }
                    try await Task.sleep(for: .seconds(1))
                    value = try await client.request(.status, operation: tracking)
                }
                if (action == .status || action == .start || action == .inspect), value.state == "unverified", value.models.contains(selected), connectionOnly || UserDefaults.standard.string(forKey: modelKey) == selected {
                    let next = UUID(); activeOperation = next
                    value = try await client.request(.test, model: selected, operation: next)
                    while value.working {
                        guard !Task.isCancelled, generation == id, allowed else { return }
                        status = value; guard Date() < deadline else { throw PassChatGPTError(code: "NETWORK_FAILURE") }
                        try await Task.sleep(for: .seconds(1)); value = try await client.request(.status, operation: next)
                    }
                    guard !Task.isCancelled, generation == id, allowed else { return }; status = value
                }
                if let model = value.confirmedModel {
                    selected = model; UserDefaults.standard.set(model, forKey: modelKey)
                    UserDefaults.standard.set("bridge", forKey: PassSIWCAccount.selectionKey)
                    store.setPassConnection(model)
                    if connectionOnly { dismiss() }
                } else {
                    store.setPassConnection(nil)
                    if value.code == "DISCONNECTED" || value.state == "disconnected" { UserDefaults.standard.removeObject(forKey: modelKey) }
                }
            } catch is CancellationError {} catch { if generation == id, !Task.isCancelled { store.setPassConnection(nil); errorCode = (error as? PassChatGPTError)?.code ?? "NETWORK_FAILURE" } }
        }
    }
    private func stopRemote() {
        guard let op = status.flatMap({ $0.operation }).flatMap({ UUID(uuidString: $0) }), let connection else { return }
        let client = PassChatGPTClient(connection: connection)
        Task { _ = try? await client.request(.cancel, operation: op) }
    }
    private func suspend() {
        generation = UUID(); job?.cancel(); job = nil; activeOperation = nil; status = nil
    }
    private func stop() {
        let op = activeOperation; suspend()
        if let op, let connection { let client = PassChatGPTClient(connection: connection); Task { _ = try? await client.request(.cancel, operation: op) } }
    }
    private func explanation(_ code: String) -> String {
        switch code {
        case "INVALID_PAIRING", "PAIRING_DENIED": return sidText("Проверь адрес HTTPS, UUID и ключ подключения.", "Check HTTPS address, UUID and pairing token.")
        case "GATEWAY_UNREACHABLE", "NETWORK_FAILURE": return sidText("Проверь доступность Mac, приватный HTTPS и сеть.", "Check Mac availability, private HTTPS and network.")
        case "USAGE_LIMIT", "BILLING_UNAVAILABLE": return sidText("OpenAI ограничил доступ. Платный API не используется автоматически.", "OpenAI limited access. No automatic paid API fallback.")
        case "DEVICE_AUTH_DISABLED", "BROWSER_CALLBACK_REQUIRED": return sidText("Проверь разрешение входа по коду устройства в настройках безопасности ChatGPT.", "Check device-code sign-in in ChatGPT security settings.")
        case "AUTH_EXPIRED", "AUTH_TIMEOUT": return sidText("Авторизация истекла. Подключись повторно.", "Authorization expired. Reconnect.")
        case "CLI_CONTRACT_UNKNOWN", "CLI_INCOMPATIBLE", "CLI_NOT_FOUND": return sidText("Проверь установленную версию OpenClaw на Mac.", "Check the installed OpenClaw version on the Mac.")
        case "MODEL_UNAVAILABLE": return sidText("Модель недоступна. Обнови список и выбери другую.", "Model unavailable. Refresh and choose another.")
        default: return sidText("Операция не подтверждена. Проверь подключение и повтори вручную.", "Operation not verified. Check the connection and retry manually.")
        }
    }
}


/// New connections use the registered mobile Sign in with ChatGPT flow. Existing
/// private OpenClaw pairs remain usable; they are not a prerequisite for mobile login.
@MainActor struct PassChatGPTSettingsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @State private var job: Task<Void, Never>?
    @State private var attempt = UUID()
    @State private var errorCode: String?
    @State private var started = false
    @State private var legacy = false
    @State private var confirmLogout = false
    let connectionOnly: Bool
    init(connectionOnly: Bool = false) { self.connectionOnly = connectionOnly }
    private var account: PassSIWCAccount { .shared }
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Image("PassChatGPTMark").resizable().renderingMode(.template).scaledToFit().frame(width: 64, height: 64).accessibilityHidden(true)
                Text(account.connected ? "ChatGPT" : sidText("Подключить ChatGPT", "Connect ChatGPT")).font(.largeTitle.bold())
                Text(sidText("Войдите в свой аккаунт ChatGPT и разрешите использование доступных моделей. Ваши секреты остаются в локальном сейфе.", "Sign in to your ChatGPT account and allow access to eligible models. Your secrets remain in the local vault.")).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                if let email = account.email { Text(email).font(.subheadline).privacySensitive() }
                if job != nil {
                    ProgressView(sidText("Подключаем ChatGPT…", "Connecting ChatGPT…"))
                    Button(sidText("Отменить", "Cancel"), action: stop).buttonStyle(SpyderActionButtonStyle(.secondary))
                } else {
                    Button("Continue with ChatGPT") { connect(restore: false) }.buttonStyle(SpyderActionButtonStyle(.primary))
                    if account.connected {
                        Button(sidText("Проверить подключение", "Check connection")) { connect(restore: true) }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        Button(sidText("Отключить аккаунт", "Disconnect account"), role: .destructive) { confirmLogout = true }.frame(minHeight:44)
                    }
                }
                if let code = errorCode {
                    Text(explanation(code)).foregroundStyle(WalletTheme.secondary).font(.footnote).multilineTextAlignment(.center)
                    Text(code).font(.caption.monospaced()).foregroundStyle(WalletTheme.secondary)
                    if code == "REVOCATION_UNCONFIRMED", let url=URL(string:"https://chatgpt.com/#settings/ConnectedApps") { Link(sidText("Управлять подключениями ChatGPT", "Manage ChatGPT connections"), destination:url) }
                }
                if !account.connected, PassChatGPTKeychain.read() != nil, job == nil {
                    Button(sidText("Использовать ранее настроенный OpenClaw", "Use existing OpenClaw connection")) { legacy = true }.font(.footnote).frame(minHeight:44)
                }
            }.frame(maxWidth: 460).padding(WalletTheme.pageInset).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.topBarTrailing) { Button(sidText("Готово", "Done")) { stop(); dismiss() } } }
        .task { if connectionOnly && !started { started=true; connect(restore: account.connected) } }
        .onDisappear { stop() }
        .sheet(isPresented:$legacy, onDismiss: { if connectionOnly, store.passVerifiedModel != nil { dismiss() } }) { NavigationStack { PassLegacyChatGPTSettingsView(connectionOnly: true).environmentObject(store) }.spyderNativeSheetChrome() }
        .confirmationDialog(sidText("Отключить ChatGPT?", "Disconnect ChatGPT?"),isPresented:$confirmLogout) {
            Button(sidText("Отключить", "Disconnect"),role:.destructive) { disconnect() }
        }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func connect(restore:Bool) {
        guard job==nil else{return}; let id=UUID();attempt=id;errorCode=nil
        job=Task { @MainActor in
            defer { if attempt==id {job=nil} }
            do {
                let model: String
                if restore { model=try await account.verify(preferred: UserDefaults.standard.string(forKey:"spyder.pass.chatgpt.selected.v1")) }
                else { model=try await account.signIn() }
                try Task.checkCancellation();guard attempt==id else{return}
                UserDefaults.standard.set(model,forKey:"spyder.pass.chatgpt.selected.v1");store.setPassConnection(model)
                if connectionOnly { dismiss() }
            } catch is CancellationError {} catch {
                guard attempt==id,!Task.isCancelled else{return}
                store.setPassConnection(nil);errorCode=(error as? PassChatGPTError)?.code ?? "AUTH_FAILED"
            }
        }
    }
    private func stop(){attempt=UUID();job?.cancel();job=nil;account.cancelLogin()}
    private func disconnect(){guard job==nil else{return};let id=UUID();attempt=id;errorCode=nil;store.setPassConnection(nil);UserDefaults.standard.removeObject(forKey:"spyder.pass.chatgpt.selected.v1");job=Task { @MainActor in
        defer {if attempt==id {job=nil}}
        do {try await account.signOut()} catch {if attempt==id {errorCode=(error as? PassChatGPTError)?.code ?? "AUTH_FAILED"}}
    }}
    private func explanation(_ code:String)->String {
        switch code {
        case "SIWC_NOT_CONFIGURED":return sidText("В этой сборке ещё не зарегистрирован мобильный OAuth-клиент Spider. Требуется настройка разработчиком; вводить ключи пользователю не нужно.", "This build does not have a registered Spider mobile OAuth client. Developer setup is required; users do not need to enter keys.")
        case "SIWC_OS_REQUIRED":return sidText("Для защищённого возврата из браузера требуется iOS 17.4 или новее.", "Secure browser return requires iOS 17.4 or later.")
        case "PLAN_ACCESS_DENIED":return sidText("ChatGPT не разрешил использовать модели по подписке для этого приложения. Проверь разрешения аккаунта.", "ChatGPT has not granted plan model access to this app. Check your account permissions.")
        case "USAGE_LIMIT":return sidText("Достигнут лимит ChatGPT. Платный API автоматически не подключается.", "ChatGPT usage limit reached. No automatic paid API fallback.")
        case "AUTH_EXPIRED":return sidText("Срок авторизации истёк. Войдите снова.", "Authorization expired. Sign in again.")
        case "REVOCATION_UNCONFIRMED":return sidText("Локальный выход выполнен, но отзыв сессии в OpenAI не подтверждён. Проверь подключения в настройках ChatGPT.", "Signed out locally, but remote revocation is not confirmed. Check connections in ChatGPT settings.")
        case "AUTH_CANCELLED":return sidText("Вход отменён.", "Sign-in cancelled.")
        default:return sidText("Не удалось подтвердить подключение. Попробуйте ещё раз.", "Connection could not be verified. Try again.")
        }
    }
}

/// Provider choice is independent of the encrypted vault and never opens it implicitly.
@MainActor struct PassProviderCards: View {
    let checking: Bool
    let connect: () -> Void
    let library: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sidText("Подключите интеллект", "Connect intelligence")).font(.largeTitle.bold())
            Text(sidText("Выберите аккаунт для общения с Spider Pass.", "Choose an account to chat with Spider Pass.")).foregroundStyle(WalletTheme.secondary)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image("PassChatGPTMark").resizable().renderingMode(.template).scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) { Text("ChatGPT").font(.title2.bold()); Text("OpenAI").font(.subheadline).foregroundStyle(WalletTheme.secondary) }
                    Spacer()
                }
                if checking { ProgressView().frame(maxWidth: .infinity).accessibilityLabel(sidText("Проверяем подключение", "Checking connection")) }
                else { Button(sidText("Подключить ChatGPT", "Connect ChatGPT"), action: connect).buttonStyle(SpyderActionButtonStyle(.primary)) }
            }.padding(20).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkle").font(.title)
                    VStack(alignment: .leading, spacing: 4) { Text("Claude").font(.title2.bold()); Text("Anthropic").font(.subheadline).foregroundStyle(WalletTheme.secondary) }
                    Spacer()
                }
                Text(sidText("Подключение пока недоступно в этой версии.", "Connection is not available in this version yet.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
            }.padding(20).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
            Button(action: library) { Label(sidText("Локальная библиотека", "Local library"), systemImage: "folder").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain)
            Label(sidText("Ваши данные хранятся локально", "Your data stays on this device"), systemImage: "lock.shield").font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.foregroundStyle(WalletTheme.ink)
    }
}
