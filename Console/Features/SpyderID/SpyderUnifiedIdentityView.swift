import SpyderCore
import SwiftUI
import LocalAuthentication
import PhotosUI
import UIKit

/// Wallet-derived identity, separate from existing messaging credentials.
struct SpyderUnifiedIdentityView: View {
    @EnvironmentObject private var access: WalletAccess
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    var body: some View {
#if SPYDER_MESSENGER_V2
        SpyderIdentityPlatformHome()
#else
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let ticket = access.identityTicket {
                    SpyderLocalProfileSummary(ticket: ticket)
                }
                SpyderWalletIdentityContent()
                WalletCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Блокировка приложения", isOn: Binding(get: { access.appLockEnabled }, set: { access.setAppLockEnabled($0) }))
                        Picker("Внешний вид", selection: $appearance) {
                            Text("Системный").tag(WalletAppearance.system.rawValue)
                            Text("Светлый").tag(WalletAppearance.light.rawValue)
                            Text("Тёмный").tag(WalletAppearance.dark.rawValue)
                        }
                        NavigationLink("Уведомления и звуки") { SpyderNotificationSettingsView() }
                        NavigationLink("Spyder Storage") { SpyderStorageStatusView() }
                        NavigationLink(sidText("Восстановление Spider ID", "Spider ID recovery")) { SpiderRecoveryPhraseView() }
                        HStack { Text(sidText("Язык приложения", "App language")); Spacer(); SpiderLanguageMenu(language: $language) }
                        NavigationLink(sidText("Условия использования", "Terms of Use")) { SpiderLegalView(document: .terms) }
                        NavigationLink(sidText("Политика конфиденциальности", "Privacy Policy")) { SpiderLegalView(document: .privacy) }
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
            .background(WalletTheme.canvas).navigationTitle("Spyder ID").navigationBarTitleDisplayMode(.inline)
#endif
    }
}

#if SPYDER_MESSENGER_V2
/// Explicit authentication for the existing certified registry and device actions.
@MainActor struct SpyderIdentityDevicesPage: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(sidText("Твой ID в сети", "Your network identity", "Tarmoqdagi ID ingiz"))
                    .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(sidText("Подтверди доступ, чтобы проверить реестр и управлять доверенными устройствами. Не передавай фразу восстановления.", "Confirm access to inspect the registry and manage trusted devices. Never share your recovery phrase.", "Reyestrni tekshirish va ishonchli qurilmalarni boshqarish uchun kirishni tasdiqlang. Tiklash iborasini hech kimga bermang."))
                    .foregroundStyle(WalletTheme.secondary)
                SpyderWalletIdentityContent()
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
            .navigationTitle(sidText("Устройства и ID", "Devices and ID", "Qurilmalar va ID")).navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct SpyderIdentitySecurityPage: View {
    @EnvironmentObject private var access: WalletAccess
    var body: some View {
        List {
            Section {
                Toggle(sidText("Блокировка приложения", "App lock", "Ilovani qulflash"),
                       isOn: Binding(get: { access.appLockEnabled }, set: { access.setAppLockEnabled($0) }))
                    .tint(WalletTheme.accent)
                Button {
                    guard access.sessionReady, access.unlocked else { return }
                    access.lock()
                } label: {
                    Label(sidText("Заблокировать сейчас", "Lock now", "Hozir qulflash"), systemImage: "lock")
                }.disabled(!access.sessionReady || !access.unlocked)
            } header: { Text(sidText("Защита приложения", "App protection", "Ilova himoyasi")) }
            footer: {
                Text(sidText("Автоблокировка необязательна. Секретные ключи и Pass по-прежнему защищены системой, даже когда блокировка приложения выключена.", "App lock is optional. Private keys and Pass remain protected by the system even when app lock is off.", "Ilovani avtomatik qulflash ixtiyoriy. Ilova qulfi o‘chiq bo‘lsa ham maxfiy kalitlar va Pass tizim orqali himoyalanadi."))
            }
            Section {
                NavigationLink { SpiderRecoveryPhraseView() } label: {
                    Label(sidText("Восстановление Spider ID", "Spider ID recovery", "Spider ID ni tiklash"), systemImage: "key.horizontal")
                }
                NavigationLink { SpyderIdentityDevicesPage() } label: {
                    Label(sidText("Доверенные устройства", "Trusted devices", "Ishonchli qurilmalar"), systemImage: "iphone.and.arrow.forward")
                }
                NavigationLink { SpyderNativeWebAccessView() } label: {
                    Label(sidText("Вход на id.spyder.ac", "Sign in to id.spyder.ac", "id.spyder.ac saytiga kirish"), systemImage: "globe")
                }
            } header: { Text(sidText("Идентификация", "Identity", "Identifikatsiya")) }
            Section {
                NavigationLink { SpiderConversationPrivacySettings() } label: {
                    Label(sidText("Конфиденциальность переписки", "Conversation privacy", "Yozishmalar maxfiyligi"), systemImage: "lock.shield")
                }
            } header: { Text(sidText("Конфиденциальность", "Privacy", "Maxfiylik")) }
        }.navigationTitle(sidText("Безопасность", "Security", "Xavfsizlik"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct SpyderIdentitySettingsPage: View {
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    private var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return version + " (" + build + ")"
    }
    var body: some View {
        List {
            Section {
                Picker(sidText("Внешний вид", "Appearance", "Ko‘rinish"), selection: $appearance) {
                    Text(sidText("Системный", "System", "Tizim")).tag(WalletAppearance.system.rawValue)
                    Text(sidText("Светлый", "Light", "Yorug‘")).tag(WalletAppearance.light.rawValue)
                    Text(sidText("Тёмный", "Dark", "Qorong‘i")).tag(WalletAppearance.dark.rawValue)
                }
                HStack { Text(sidText("Язык приложения", "App language", "Ilova tili")); Spacer(); SpiderLanguageMenu(language: $language) }
            } header: { Text(sidText("Приложение", "Application", "Ilova")) }
            Section {
                NavigationLink { SpyderNotificationSettingsView() } label: {
                    Label(sidText("Уведомления и звуки", "Notifications and sounds", "Bildirishnomalar va tovushlar"), systemImage: "bell")
                }
                NavigationLink { SpyderIdentitySecurityPage() } label: {
                    Label(sidText("Безопасность", "Security", "Xavfsizlik"), systemImage: "lock.shield")
                }
                NavigationLink { SpyderStorageStatusView() } label: { Label("Spyder Storage", systemImage: "externaldrive") }
            }
            Section {
                NavigationLink { SpiderLegalView(document: .terms) } label: {
                    Text(sidText("Условия использования", "Terms of Use", "Foydalanish shartlari"))
                }
                NavigationLink { SpiderLegalView(document: .privacy) } label: {
                    Text(sidText("Политика конфиденциальности", "Privacy Policy", "Maxfiylik siyosati"))
                }
                LabeledContent(sidText("Версия приложения", "App version", "Ilova versiyasi"), value: version)
            } header: { Text(sidText("О приложении", "About", "Ilova haqida")) }
        }.navigationTitle(sidText("Настройки", "Settings", "Sozlamalar")).navigationBarTitleDisplayMode(.inline)
    }
}
#endif

@MainActor struct SpyderWalletIdentityContent: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var identity: String?
    @State private var pairingDeviceKey = ""
    @State private var pairingTemplate = ""
    @State private var pairingGenesis = ""
    @State private var pairingController = ""
    @State private var pairingResponse = ""
    @State private var pairingBusy = false
    @State private var revealBusy = false
    @State private var needsRepair = false
    @State private var revealedEpoch: UUID?
    @State private var generation = UUID()
    @State private var revealTask: Task<Void, Never>?
    @State private var pairingTask: Task<Void, Never>?
    @State private var authContext: LAContext?
    @State private var nickname = ""
    @State private var status: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
                Label(sidText("Криптографическая личность", "Cryptographic identity"), systemImage: "fingerprint")
                    .font(.headline)
                Text("Spyder ID").font(.subheadline).foregroundStyle(WalletTheme.secondary)
                if let identity, wallet.unlocked, revealedEpoch == wallet.identitySessionEpoch {
                    VStack(alignment: .leading, spacing: 12) {
                            Text(sidText("Криптографический ID", "Cryptographic ID")).font(.headline)
                            Text(identity).font(.footnote.monospaced()).textSelection(.enabled)
                            Divider()
                            TextField(sidText("Локальная метка", "Local label"), text: $nickname).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(sidText("Сохранить метку", "Save label")) {
                                guard wallet.unlocked, phase == .active, revealedEpoch == wallet.identitySessionEpoch,
                                      wallet.identityTicket?.identityID == identity else { reset(); return }
                                let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard value.range(of: "^[A-Za-z0-9_]{3,32}$", options: .regularExpression) != nil else { status = sidText("3–32 латинских символа, цифры или _", "3–32 letters, digits or _"); return }
                                UserDefaults.standard.set(value, forKey: "spyder.identity.localname.v1." + identity); nickname = value
                                status = sidText("Метка сохранена только на устройстве.", "Label saved on this device only.")
                            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    }
                    #if SPYDER_MESSENGER_V2
                    if !pairingDeviceKey.isEmpty {
                        SpyderNetworkIdentityPanel(identity: identity, device: pairingDeviceKey).id(identity + pairingDeviceKey)
                    }
                    #else
                    if !pairingDeviceKey.isEmpty {
                        DisclosureGroup("Identity Devnet") {
                            Text("Test identities only. Compare the network genesis and controller key directly with your trusted Root device. This creates a signed request, not a confirmed registration.").font(.footnote)
                            Text(pairingDeviceKey).font(.footnote.monospaced()).textSelection(.enabled)
                            TextField("Trusted genesis hash", text: $pairingGenesis).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("Trusted controller key", text: $pairingController).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("Root pairing template JSON", text: $pairingTemplate, axis: .vertical).lineLimit(2...5).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Sign device request · free") { signPairing(identity) }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(pairingBusy || pairingGenesis.count != 64 || pairingController.count != 64 || pairingTemplate.isEmpty)
                            if !pairingResponse.isEmpty { Text(pairingResponse).font(.caption.monospaced()).textSelection(.enabled); ShareLink(item: pairingResponse) { Label("Share signed request", systemImage: "square.and.arrow.up") } }
                        }
                    }
                    #endif
                } else {
                    if revealBusy {
                        ProgressView(sidText("Подтверждаем доступ", "Confirming access", "Kirish tasdiqlanmoqda"))
                        Button(sidText("Отмена", "Cancel", "Bekor qilish")) { reset() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    } else {
                        let repair = needsRepair || wallet.identityTicket == nil
                        if repair {
                            Text(sidText("Можно восстановить локальную привязку с уже сохранённым корневым аккаунтом. Это не создаёт отдельную личность в сети.", "Repair the local binding using the existing root account. This does not create a separate network identity.", "Mahalliy bog‘lanishni mavjud asosiy akkaunt orqali tiklash mumkin. Bu tarmoqda alohida ID yaratmaydi."))
                                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        }
                        Button { unlock(repair: repair) } label: {
                            Label(repair ? sidText("Восстановить привязку", "Repair binding", "Bog‘lanishni tiklash") : sidText("Показать ID", "Show ID", "ID ni ko‘rsatish"), systemImage: "faceid")
                        }.buttonStyle(SpyderActionButtonStyle()).disabled(!wallet.unlocked || phase != .active)
                    }
                }
                Text(SpyderMessengerCutoverPolicy.candidate ? sidText("Spider ID восстанавливается из 24 слов. Публичное имя подтверждается сетью; локальная метка не меняет это имя.", "Spider ID is recovered from 24 words. The public name is verified by the network; the local label does not change it.") : sidText("ID восстанавливается из основной seed-фразы из 24 слов. Локальная метка не является глобальным username.", "The ID derives from the primary 24-word recovery phrase. The local label is not a global username."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let status { Text(status).font(.footnote).foregroundStyle(WalletTheme.secondary) }
        }.padding(18).modifier(SpyderCardSurface()).foregroundStyle(WalletTheme.ink)
        .onChange(of: wallet.identitySessionEpoch) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
        .onDisappear { reset() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay { if phase != .active && identity != nil { WalletTheme.canvas } }
    }
    private func unlock(repair: Bool) {
        guard wallet.unlocked, wallet.sessionReady, phase == .active, !revealBusy else { return }
        let epoch = wallet.identitySessionEpoch, token = UUID()
        generation = token; revealBusy = true; status = nil
        let context = LAContext(); authContext = context
        revealTask = Task { @MainActor in
            let current: () -> Bool = {
                generation == token && !Task.isCancelled && wallet.unlocked &&
                    wallet.identitySessionEpoch == epoch && phase != .background
            }
            defer { context.invalidate(); if generation == token { revealBusy = false; authContext = nil; revealTask = nil } }
            do {
                if !repair, let ticket = wallet.identityTicket {
                    // Normal device inspection reads only the protected identity
                    // certificate, not the recovery phrase or decrypted Pass records.
                    let response = try await Task.detached(priority: .userInitiated) { () throws -> (String, String)? in
                        guard let cert = try PersonalIdentityStore.unlock(role: .wallet, context: context) else { return nil }
                        guard cert.verify(), cert.role == .wallet, cert.identityID == ticket.identityID else { throw SpyderIDFailure.identityMismatch }
                        return (cert.identityID, IdentityConsensusPairing.deviceKey(cert))
                    }.value
                    guard current(), wallet.isCurrentIdentity(ticket, active: phase != .background) else { return }
                    guard let (id, key) = response else {
                        needsRepair = true
                        status = sidText("Локальный ключ устройства отсутствует. Восстанови привязку существующего ID.", "The local device key is missing. Repair the existing ID binding.", "Mahalliy qurilma kaliti topilmadi. Mavjud ID bog‘lanishini tiklang.")
                        return
                    }
                    publish(id: id, device: key)
                } else {
                    // The original authenticated repair path is preserved, but
                    // runs only after an explicit repair choice, never home startup.
                    let prepared = try await SpyderPersonalSetup.shared.prepare(accounts: wallet.accounts.map(\.id), context: context)
                    guard current() else { return }
                    wallet.refreshIdentityBinding()
                    guard let ticket = wallet.identityTicket, ticket.identityID == prepared.binding.identityID,
                          ticket.rootAccountID == prepared.binding.accountID else { throw SpyderIDFailure.identityMismatch }
                    publish(id: ticket.identityID, device: IdentityConsensusPairing.deviceKey(prepared.certificate))
                }
            } catch {
                guard current() else { return }
                status = sidText("Не удалось подтвердить доступ к ID. Ключи не заменены. Повтори попытку.", "Could not confirm ID access. Keys were not replaced. Try again.", "ID ga kirishni tasdiqlab bo‘lmadi. Kalitlar almashtirilmadi. Qayta urinib ko‘ring.")
            }
        }
    }
    private func publish(id: String, device: String) {
        guard wallet.unlocked, phase != .background, wallet.identityTicket?.identityID == id else { return }
        revealedEpoch = wallet.identitySessionEpoch
        identity = id; pairingDeviceKey = device
        nickname = UserDefaults.standard.string(forKey: "spyder.identity.localname.v1." + id) ?? ""
        needsRepair = false; status = nil
    }
    private func signPairing(_ expected: String) {
        guard wallet.unlocked, !pairingBusy, phase == .active, revealedEpoch == wallet.identitySessionEpoch else { return }
        pairingBusy = true
        let token = generation, epoch = wallet.identitySessionEpoch
        let template = pairingTemplate, genesis = pairingGenesis, controller = pairingController
        pairingTask = Task { @MainActor in
            defer { if generation == token { pairingBusy = false; pairingTask = nil } }
            do {
                let response = try await PersonalIdentityStore.consensusPairingRequest(role: .wallet, template: template, expectedGenesis: genesis, expectedController: controller, expectedIdentity: expected)
                guard generation == token, !Task.isCancelled, wallet.unlocked, phase == .active,
                      wallet.identitySessionEpoch == epoch, identity == expected else { return }
                pairingResponse = response; status = "Signed request only. Approve on Root and verify certified state."
            } catch {
                if generation == token, wallet.identitySessionEpoch == epoch, identity == expected { status = error.localizedDescription }
            }
        }
    }
    private func reset() {
        generation = UUID(); revealTask?.cancel(); revealTask = nil; pairingTask?.cancel(); pairingTask = nil
        authContext?.invalidate(); authContext = nil; revealBusy = false; pairingBusy = false
        revealedEpoch = nil; needsRepair = false
        identity = nil; nickname = ""; status = nil; pairingDeviceKey = ""; pairingTemplate = ""; pairingGenesis = ""; pairingController = ""; pairingResponse = ""
    }
}

struct SpyderConnectedAccountsView: View {
    var body: some View {
        List {
            Section {
                ForEach(["Google", "Apple", "Microsoft"], id: \.self) { name in
                    HStack {
                        Image(systemName: "envelope").frame(width: 30)
                        Text(name)
                        Spacer(); Text(sidText("Не подключено", "Not connected")).font(.caption).foregroundStyle(WalletTheme.secondary)
                    }.accessibilityElement(children: .combine)
                }
            } footer: {
                Text(sidText("Почта не обязательна. Подключение внешних аккаунтов ещё не реализовано.", "Email is optional. External account connection is not implemented yet."))
            }
        }.navigationTitle(sidText("Подключённые аккаунты", "Connected accounts")).navigationBarTitleDisplayMode(.inline)
    }
}

struct SpyderStorageStatusView: View {
    @EnvironmentObject private var wallet: WalletAccess
    var onOpenVault: (() -> Void)? = nil
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 52)).foregroundStyle(WalletTheme.accentText)
                    .padding(.top, 16).accessibilityHidden(true)
                Text("Private Storage").font(.title2.weight(.semibold))
                Text(sidText("Сеть хранения ещё не запущена", "Storage network is not live yet")).foregroundStyle(WalletTheme.secondary)
                WalletCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(sidText("Локальное зашифрованное хранилище", "Local encrypted vault"), systemImage: "iphone")
                        Divider()
                        Label(sidText("Сетевые копии недоступны", "Network backups unavailable"), systemImage: "wifi.slash")
                        Divider()
                        Label(sidText("Резервная копия через файл", "File-based backup"), systemImage: "doc.zipper")
                    }
                }
                Text(sidText("Для восстановления нужны экспортированный файл и соответствующий ключ или seed-фраза. Автоматическая синхронизация пока недоступна.", "Recovery requires the exported file and its matching key or recovery phrase. Automatic sync is not available.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                NavigationLink { PersonalStorageView(role: .wallet, domain: .vault, vaultExporter: {
                    let context = LAContext(); defer { context.invalidate() }
                    let accounts = await MainActor.run { wallet.accounts.map(\.id) }
                    let prepared = try await SpyderPersonalSetup.shared.prepare(accounts: accounts, context: context)
                    try Task.checkCancellation()
                    let records = prepared.records
                    return try records.compactMap { item in
                        guard item.passkey == nil, item.isDraft != true else { return nil }
                        switch item.kind {
                        case .passwords: return try PersonalVaultEntry(id: item.id, title: item.title, login: item.username, secret: item.password, website: item.website, note: item.note)
                        case .notes: return try PersonalVaultEntry(id: item.id, title: item.title, login: "", secret: item.note)
                        case .documents: guard let bytes = item.fileData, bytes.starts(with: Data("%PDF-".utf8)), bytes.count <= 3_000_000 else { return nil }; return try PersonalVaultEntry(id: item.id, title: item.title, login: "", secret: "", document: bytes, note: item.note)
                        }
                    }
                }) } label: { Label("Shared Vault · test", systemImage: "lock.shield") }
                if let onOpenVault {
                    Button(sidText("Открыть Vault", "Open Vault"), action: onOpenVault).buttonStyle(SpyderActionButtonStyle())
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).navigationTitle("Spyder Storage").navigationBarTitleDisplayMode(.inline)
    }
}


/// Device/conversation-scoped preferences, committed by the native encrypted journal.
/// Not a network-wide ban, and not a recall of previously sent ciphertext.
@MainActor struct SpiderContactPrivacyControls: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    let peer: String
    @State private var busy = false
    @State private var confirmBlock = false
    @State private var error = false
    private var privacy: SpyderNativeWalletBackend.ContactPrivacy? { chat.nativeChatState[peer]?.privacy }
    var body: some View {
        Section {
            if let privacy {
                Toggle(sidText("Подтверждения прочтения", "Read receipts"), isOn: Binding(get: { privacy.share_read }, set: { change(.shareRead($0)) }))
                    .disabled(busy || privacy.blocked || !chat.candidateReady)
                Toggle(sidText("Статус активности и печати", "Activity and typing status"), isOn: Binding(get: { privacy.share_activity }, set: { change(.shareActivity($0)) }))
                    .disabled(busy || privacy.blocked || !chat.candidateReady)
                if privacy.blocked {
                    Button(sidText("Разблокировать переписку", "Unblock conversation")) { change(.blockContact(false)) }.disabled(busy || !chat.candidateReady)
                } else {
                    Button(role: .destructive) { confirmBlock = true } label: { Text(sidText("Заблокировать переписку", "Block conversation")) }.disabled(busy || !chat.candidateReady)
                }
            } else {
                Button(sidText("Загрузить настройки", "Load preferences")) { Task { await chat.refreshNativeState(peer: peer) } }.disabled(!chat.candidateReady)
            }
            if busy { ProgressView() }
            if error { Text(sidText("Изменение не подтверждено. Повтори попытку.", "Change not confirmed. Try again.")).font(.footnote).foregroundStyle(WalletTheme.secondary) }
        } header: { Text(sidText("Конфиденциальность", "Privacy")) }
        footer: { Text(sidText("Настройки относятся к этой переписке и устройству. Блокировка приостанавливает отправку и получение; ранее переданные сообщения не отзываются. После разблокировки очередь может продолжить доставку. Это не блокировка всей личности во всей сети.", "These settings apply to this conversation and device. Blocking pauses sending and receiving; previously transmitted messages are not recalled. Queued delivery may resume after unblocking. This is not a network-wide identity ban.")) }
        .task(id: peer) { await chat.refreshNativeState(peer: peer) }
        .confirmationDialog(sidText("Заблокировать переписку?", "Block this conversation?"), isPresented: $confirmBlock, titleVisibility: .visible) {
            Button(sidText("Заблокировать", "Block"), role: .destructive) { change(.blockContact(true)) }
            Button(sidText("Отмена", "Cancel"), role: .cancel) {}
        }
    }
    private func change(_ change: SpyderNativeWalletBackend.LocalChange) {
        guard !busy, phase == .active, let epoch = chat.candidateMessageEpoch else { return }
        busy = true; error = false
        Task { let ok = await chat.changeNativeState(peer: peer, change: change, requiredEpoch: epoch); busy = false; if chat.candidateMessageEpoch == epoch { error = !ok } }
    }
}

@MainActor struct SpiderConversationPrivacySettings: View {
    @EnvironmentObject private var chat: SpyderChatStore
    var body: some View {
        List {
            Section {
                Label(sidText("Личные сообщения требуют сквозного шифрования", "Personal messages require end-to-end encryption"), systemImage: "lock.shield")
                Text(sidText("Настройки ниже действуют для известных переписок на этом устройстве, а не для всей сети.", "Settings below apply to known conversations on this device, not the entire network.")).font(.footnote)
            }
            Section(sidText("Переписки", "Conversations")) {
                if !chat.candidateReady { Text(sidText("Подключение недоступно", "Connection unavailable")) }
                else if chat.contacts.isEmpty { Text(sidText("Пока нет доступных контактов", "No available contacts yet")) }
                else {
                    ForEach(chat.contacts) { person in
                        NavigationLink {
                            List { SpiderContactPrivacyControls(peer: person.id) }.navigationTitle(person.username ?? person.name)
                        } label: {
                            HStack { Text(person.username ?? person.name); Spacer(); if chat.nativeChatState[person.id]?.privacy?.blocked == true { Image(systemName: "nosign").accessibilityLabel(sidText("Заблокировано", "Blocked")) } }
                        }
                    }
                }
            }
        }.navigationTitle(sidText("Конфиденциальность", "Privacy")).navigationBarTitleDisplayMode(.inline)
    }
}

/// Edit only the existing Genesis draft, never reassign a certified name.
/// Metadata and photo are separate confirmed local operations. No remote upload.
@MainActor struct SpiderLocalProfileSettings: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    var onSaved: (() -> Void)? = nil
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var baseline: SpiderGenesisPolicy.Profile?
    @State private var loadedEpoch: UUID?
    @State private var loadedAccount: String?
    @State private var loadedIdentity: String?
    @State private var status = ""
    @State private var photoStatus = ""
    @State private var storedPhoto: Data?
    @State private var stagedPhoto: Data?
    @State private var displayedPhoto: UIImage?
    @State private var picker: PhotosPickerItem?
    @State private var photoTask: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var photoBusy = false
    @State private var photoReadable = false
    @State private var confirmRemove = false
    private var current: Bool {
        phase == .active && access.unlocked && loadedEpoch == access.identitySessionEpoch
            && loadedAccount == access.identityTicket?.rootAccountID
            && loadedIdentity == access.identityTicket?.identityID && loadedAccount != nil
    }
    private var textValid: Bool {
        profile.name.count <= SpyderIdentityProfilePolicy.maxName && profile.bio.count <= SpyderIdentityProfilePolicy.maxBio
    }
    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Group {
                        if let displayedPhoto { Image(uiImage: displayedPhoto).resizable().scaledToFill() }
                        else { Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(WalletTheme.secondary).padding(8) }
                    }.frame(width: 76, height: 76).background(WalletTheme.surface).clipShape(Circle()).accessibilityHidden(true)
                    PhotosPicker(selection: $picker, matching: .images) {
                        Label(sidText("Выбрать фото", "Choose photo", "Rasm tanlash"), systemImage: "photo")
                            .frame(minHeight: 44)
                    }.disabled(!current || !photoReadable || photoBusy)
                }
                if photoBusy { ProgressView() }
                if stagedPhoto != nil {
                    Button(sidText("Сохранить фото", "Save photo", "Rasmni saqlash")) { savePhoto(remove: false) }.disabled(!current || photoBusy)
                    Button(sidText("Отменить выбор", "Discard selection", "Tanlovni bekor qilish"), role: .cancel) { discardPhoto() }.disabled(photoBusy)
                } else if storedPhoto != nil {
                    Button(sidText("Удалить фото", "Remove photo", "Rasmni o‘chirish"), role: .destructive) { confirmRemove = true }
                        .disabled(!current || photoBusy)
                }
                if !photoStatus.isEmpty { Text(photoStatus).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            } header: { Text(sidText("Фото профиля", "Profile photo", "Profil rasmi")) }
            Section {
                TextField(sidText("Имя", "Name", "Ism"), text: $profile.name).textContentType(.name)
                TextField(sidText("О себе", "About", "O‘zingiz haqingizda"), text: $profile.bio, axis: .vertical).lineLimit(2...4)
                Text("\(profile.name.count)/40 · \(profile.bio.count)/160").font(.caption).foregroundStyle(WalletTheme.secondary).monospacedDigit()
                Button(sidText("Сохранить на устройстве", "Save on this device", "Qurilmada saqlash")) { save() }
                    .disabled(!current || !textValid || (baseline.map { $0 == profile } ?? true))
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            } footer: {
                Text(sidText("Имя и описание пока не публикуются в сети. Это не меняет подтверждённый домен .spyder.", "Name and bio are not published to the network yet. This does not change your certified .spyder name.", "Ism va tavsif hozircha tarmoqda e’lon qilinmaydi. Bu tasdiqlangan .spyder nomini o‘zgartirmaydi."))
            }
        }.disabled(!current).navigationTitle(sidText("Локальный профиль", "Local profile", "Mahalliy profil")).navigationBarTitleDisplayMode(.inline)
        .task(id: access.identitySessionEpoch) { load() }
        .onChange(of: phase) { _, value in
            if value == .background { clear() }
            else if value == .active {
                if !current { load() }
                else if let picker, !photoBusy { preparePhoto(picker) }
            }
        }
        .onChange(of: access.unlocked) { _, value in if !value { clear() } }
        .onChange(of: picker) { _, item in if let item { preparePhoto(item) } }
        .onDisappear { clear() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
        .confirmationDialog(sidText("Удалить локальное фото?", "Remove local photo?", "Mahalliy rasmni o‘chirish?"),
                            isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(sidText("Удалить", "Remove", "O‘chirish"), role: .destructive) { savePhoto(remove: true) }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        }
    }
    private func clear() {
        generation = UUID(); photoTask?.cancel(); photoTask = nil; photoBusy = false
        loadedEpoch = nil; loadedAccount = nil; loadedIdentity = nil
        baseline = nil; profile = .init(); status = ""; photoStatus = ""
        storedPhoto = nil; stagedPhoto = nil; displayedPhoto = nil; picker = nil
        photoReadable = false; confirmRemove = false
    }
    private func load() {
        clear(); guard phase == .active, let ticket = access.identityTicket, access.isCurrentIdentity(ticket, active: true) else { return }
        loadedAccount = ticket.rootAccountID; loadedEpoch = access.identitySessionEpoch; loadedIdentity = ticket.identityID
        do {
            profile = try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID)
            baseline = profile
        } catch { status = sidText("Не удалось прочитать профиль. Данные не изменены.", "Could not read profile. Data is unchanged.", "Profilni o‘qib bo‘lmadi. Ma’lumotlar o‘zgartirilmadi.") }
        do {
            storedPhoto = try SpyderIdentityAvatarStore.read(identity: ticket.identityID)
            displayedPhoto = SpyderIdentityAvatarStore.image(storedPhoto)
            photoReadable = true
            if storedPhoto != nil && displayedPhoto == nil { photoStatus = sidText("Фото повреждено. Данные не изменены.", "Photo is damaged. Data is unchanged.", "Rasm shikastlangan. Ma’lumotlar o‘zgartirilmadi.") }
        } catch { photoStatus = sidText("Не удалось открыть фото.", "Could not open photo.", "Rasmni ochib bo‘lmadi.") }
    }
    private func save() {
        guard current, let account = loadedAccount, let baseline, textValid else { return }
        do {
            profile = try SpyderIdentityProfilePolicy.save(account: account, expected: baseline, name: profile.name, bio: profile.bio)
            self.baseline = profile
            status = sidText("Сохранено локально", "Saved locally", "Qurilmada saqlandi")
            onSaved?()
        } catch {
            status = sidText("Не удалось сохранить. Вернись на страницу и повтори.", "Could not save. Reopen the page and try again.", "Saqlab bo‘lmadi. Sahifani qayta ochib urinib ko‘ring.")
        }
    }
    private func discardPhoto() {
        stagedPhoto = nil; displayedPhoto = SpyderIdentityAvatarStore.image(storedPhoto); picker = nil; photoStatus = ""
    }
    private func preparePhoto(_ item: PhotosPickerItem) {
        guard current, photoReadable, !photoBusy else { return }
        let token = UUID(); generation = token; photoBusy = true; photoStatus = ""
        photoTask = Task { @MainActor in
            defer { if generation == token { photoBusy = false; photoTask = nil } }
            do {
                guard let input = try await item.loadTransferable(type: Data.self), input.count <= 20 * 1024 * 1024 else { throw SpyderIdentityAvatarStore.Failure.invalid }
                guard generation == token, !Task.isCancelled, current else { return }
                let prepared = try await SpyderIdentityAvatarStore.preparePhoto(input)
                guard generation == token, current, !Task.isCancelled else { return }
                stagedPhoto = prepared; displayedPhoto = SpyderIdentityAvatarStore.image(prepared)
            } catch {
                guard generation == token, current else { return }
                photoStatus = sidText("Не удалось подготовить фото. Выбери другое.", "Could not prepare photo. Choose another.", "Rasmni tayyorlab bo‘lmadi. Boshqa rasm tanlang.")
            }
            picker = nil
        }
    }
    private func savePhoto(remove: Bool) {
        guard current, photoReadable, !photoBusy, let identity = loadedIdentity, remove || stagedPhoto != nil else { return }
        do {
            let replacement = remove ? nil : stagedPhoto
            try SpyderIdentityAvatarStore.save(identity: identity, expected: storedPhoto, replacement: replacement)
            storedPhoto = replacement; discardPhoto()
            photoStatus = sidText("Фото обновлено на устройстве", "Photo updated on this device", "Rasm qurilmada yangilandi")
            onSaved?()
        } catch { photoStatus = sidText("Не удалось изменить фото. Вернись на страницу и повтори.", "Could not change photo. Reopen the page and try again.", "Rasmni o‘zgartirib bo‘lmadi. Sahifani qayta ochib urinib ko‘ring.") }
    }
}
