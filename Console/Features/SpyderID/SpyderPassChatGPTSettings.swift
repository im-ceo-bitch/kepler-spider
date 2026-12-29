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

/// Local SIWC registration. The user authorizes Spyder Pass itself on OpenAI.
@MainActor struct PassChatGPTSettingsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @State private var job: Task<Void,Never>?
    @State private var generation = UUID()
    @State private var errorCode: String?
    @State private var diagnostic: String?
    @State private var confirmForget = false
    @State private var connected = false
    @State private var registered = false
    @State private var email: String?
    let connectionOnly: Bool
    init(connectionOnly: Bool = false) { self.connectionOnly = connectionOnly }
    var body: some View {
        ScrollView {
            VStack(spacing:24) {
                Image("PassChatGPTMark").resizable().renderingMode(.template).scaledToFit().frame(width:64,height:64).accessibilityHidden(true)
                Text(connected ? sidText("Аккаунт ChatGPT", "ChatGPT account", "ChatGPT akkaunti")
                               : sidText("Подключить ChatGPT", "Connect ChatGPT", "ChatGPT ni ulash"))
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(sidText("Войди через OpenAI. Для поддерживаемых запросов используется твой план ChatGPT.", "Sign in through OpenAI. Eligible requests use your ChatGPT plan.", "OpenAI orqali kiring. Mos so‘rovlar ChatGPT tarifingizdan foydalanadi."))
                    .foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                Label(sidText("Поиск и сохранение начинаются на устройстве. Перед передачей запроса в OpenAI можно проверить текст и выбрать, добавлять ли предыдущие запросы.",
                              "Search and capture start on device. Before sending a prompt to OpenAI you can review the text and choose whether to include previous prompts.",
                              "Izlash va saqlash qurilmada boshlanadi. OpenAI ga yuborishdan oldin matnni tekshiring va avvalgi so‘rovlarni qo‘shishni tanlang."), systemImage: "hand.raised")
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                if connected,let email {Text(email).font(.subheadline).foregroundStyle(WalletTheme.secondary).privacySensitive()}
                if job != nil {
                    ProgressView(sidText("Подключаем ChatGPT…", "Connecting ChatGPT…", "ChatGPT ulanmoqda…"))
                    Button(sidText("Отменить", "Cancel", "Bekor qilish"),action:stop).buttonStyle(SpyderActionButtonStyle(.secondary))
                } else {
                    Button { connect() } label: {
                        Text(connected ? sidText("Проверить подключение", "Verify connection", "Ulanishni tekshirish") : sidText("Продолжить с ChatGPT", "Continue with ChatGPT", "ChatGPT bilan davom etish"))
                            .font(.headline).foregroundStyle(WalletTheme.onInk)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(WalletTheme.ink, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain)
                    if connected || registered {
                        Button(sidText("Войти повторно", "Sign in again", "Qayta kirish")) {connect(reauthorize:true)}.buttonStyle(SpyderActionButtonStyle(.secondary))
                        Button(sidText("Отключить аккаунт", "Disconnect account", "Akkauntni uzish"),role:.destructive) {confirmForget=true}
                    }
                }
                if let code = errorCode {
                    Text(explanation(code)).font(.subheadline).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                    DisclosureGroup(sidText("Подробности", "Details", "Tafsilotlar")) {
                        Text(code).font(.caption.monospaced()).foregroundStyle(WalletTheme.secondary)
                        if let diagnostic {
                            Text(diagnostic).font(.caption.monospaced()).foregroundStyle(WalletTheme.secondary).textSelection(.enabled)
                        }
                    }
                }
            }.frame(maxWidth:460).padding(WalletTheme.pageInset).frame(maxWidth:.infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationTitle("ChatGPT").navigationBarTitleDisplayMode(.inline)
        .toolbar {ToolbarItem(placement:.topBarTrailing) {Button(sidText("Готово", "Done", "Tayyor")) {stop();dismiss()}}}
        .interactiveDismissDisabled(job != nil)
        .task { sync() }
        .onChange(of: store.unlocked) { _, unlocked in if !unlocked { stop() } }
        .confirmationDialog(sidText("Отключить аккаунт?", "Disconnect account?", "Akkaunt uzilsinmi?"),isPresented:$confirmForget) {
            Button(sidText("Отключить", "Disconnect", "Uzish"),role:.destructive) {forget()}
        }.privacySensitive().modifier(SIDPrivacyShield())
    }
    private func sync() {let account=PassSIWCAccount.shared;connected=account.connected;registered=account.hasRegistration;email=account.email}
    private func connect(reauthorize:Bool=false) {
        guard job==nil else{return};errorCode=nil;diagnostic=nil
        let id=UUID();generation=id;let account=PassSIWCAccount.shared
        job=Task { @MainActor in
            defer {if generation==id {job=nil;sync()}}
            do {
                let model:String
                if !account.connected || reauthorize {model=try await account.signIn()}
                else {model=try await account.verify(preferred:UserDefaults.standard.string(forKey:"spyder.pass.chatgpt.selected.v1"))}
                try Task.checkCancellation();guard generation==id else{return}
                UserDefaults.standard.set(model,forKey:"spyder.pass.chatgpt.selected.v1")
                store.setPassConnection(model)
                if connectionOnly { dismiss() }
            } catch is CancellationError {} catch {
                if generation==id,!Task.isCancelled {errorCode=(error as? PassChatGPTError)?.code ?? "NETWORK_FAILURE";diagnostic=(error as? PassChatGPTError)?.diagnostic;if !account.status().verified {store.setPassConnection(nil)}}
            }
        }
    }
    private func stop() {generation=UUID();job?.cancel();job=nil;PassSIWCAccount.shared.cancelLogin()}
    private func forget() {
        guard job==nil else{return};errorCode=nil;diagnostic=nil;let id=UUID();generation=id
        job=Task { @MainActor in
            defer {if generation==id {job=nil;sync()}}
            do {try await PassSIWCAccount.shared.signOut()}
            catch {errorCode=(error as? PassChatGPTError)?.code ?? "REVOCATION_UNCONFIRMED"}
            if !PassSIWCAccount.shared.connected {store.setPassConnection(nil);UserDefaults.standard.removeObject(forKey:"spyder.pass.chatgpt.selected.v1")}
        }
    }
    private func explanation(_ code:String)->String {
        switch code {
        case "AUTH_CODE_EXPIRED":return sidText("Код входа истёк. Повторите вход: регистрация сохранена.", "The authorization code expired. Sign in again; registration is saved.")
        case "AUTH_EXPIRED":return sidText("Сессия требует обновления. Проверьте подключение или войдите повторно.", "Session needs renewal. Verify the connection or sign in again.")
        case "AUTH_CANCELLED":return sidText("Вход отменён. Можно повторить.", "Sign-in was cancelled. Try again.")
        case "AUTH_TIMEOUT":return sidText("Не получен ответ авторизации. Повторите вход, не закрывая браузер.", "No authorization callback. Retry without closing the browser.")
        case "PLAN_ACCESS_DENIED":return sidText("OpenAI не предоставил разрешение использовать план ChatGPT. Проверьте доступ и согласие.", "OpenAI did not grant ChatGPT plan usage. Check eligibility and consent.")
        case "USAGE_LIMIT":return sidText("Достигнут лимит. Платный API не используется.", "Usage limited. No paid API fallback.")
        case "ACCOUNT_MISMATCH":return sidText("Выбран другой аккаунт. Сначала отключите сохранённый аккаунт.", "Different account selected. Disconnect the saved account first.")
        case "REVOCATION_UNCONFIRMED":return sidText("Локальная авторизация удалена; отзыв доступа в OpenAI не подтверждён. Проверьте подключённые приложения в ChatGPT.", "Local credentials removed; remote revocation not confirmed. Check connected apps in ChatGPT.")
        case "AUTH_LISTENER_FAILURE", "AUTH_BROWSER_UNAVAILABLE":return sidText("Не удалось открыть защищённый вход на этом устройстве. Повторите попытку.", "Could not start secure sign-in on this device. Try again.")
        default:return sidText("Подключение не подтверждено. Попробуйте снова.", "Connection not verified. Try again.")
        }
    }
}

/// Provider choice appears only after the user opens Pass Intelligence.
/// Provider verification never grants access to encrypted records.
@MainActor struct PassProviderCards: View {
    let checking: Bool
    let connect: () -> Void
    let library: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("ChatGPT", systemImage: "bubble.left.and.bubble.right")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Для вопросов помощнику подключи аккаунт ChatGPT. Поиск и добавление записей в сейф работают без него.",
                         "Connect your ChatGPT account to use the assistant. You can search and add vault items without it.",
                         "Yordamchidan foydalanish uchun ChatGPT akkauntingizni ulang. Seyfdagi qidiruv va yozuv qo‘shish usiz ham ishlaydi."))
                .foregroundStyle(WalletTheme.secondary)
            Label(sidText("Запросы к ChatGPT передаются в OpenAI. Условия передачи данных будут показаны до подключения.",
                          "Requests to ChatGPT are sent to OpenAI. Review what is shared before connecting.",
                          "ChatGPT so‘rovlari OpenAI ga yuboriladi. Ulanishdan oldin qanday ma’lumotlar yuborilishini tekshiring."),
                  systemImage: "hand.raised").font(.subheadline).foregroundStyle(WalletTheme.secondary)
            if checking {
                ProgressView(sidText("Проверяем подключение", "Checking connection", "Ulanish tekshirilmoqda"))
                    .frame(minHeight: 52)
            } else {
                Button(sidText("Подключить ChatGPT", "Connect ChatGPT", "ChatGPT ni ulash"), action: connect)
                    .buttonStyle(SpyderActionButtonStyle(.primary)).accessibilityIdentifier("pass.intelligence.connect")
            }
            Button(action: library) {
                Label(sidText("Открыть записи", "Browse items", "Yozuvlarni ko‘rish"), systemImage: "folder")
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
        }.foregroundStyle(WalletTheme.ink)
    }
}
