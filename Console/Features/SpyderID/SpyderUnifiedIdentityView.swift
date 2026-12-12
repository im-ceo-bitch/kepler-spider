import SpyderCore
import SwiftUI
import LocalAuthentication

/// Wallet-derived identity, separate from existing messaging credentials.
struct SpyderUnifiedIdentityView: View {
    @EnvironmentObject private var access: WalletAccess
    @AppStorage("spyder.wallet.appearance") private var appearance = WalletAppearance.system.rawValue
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                SpyderWalletIdentityContent()
                WalletCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle("Блокировка приложения", isOn: Binding(get: { access.appLockEnabled }, set: { access.setAppLockEnabled($0) }))
                        Picker("Внешний вид", selection: $appearance) {
                            Text("Системный").tag(WalletAppearance.system.rawValue)
                            Text("Светлый").tag(WalletAppearance.light.rawValue)
                            Text("Тёмный").tag(WalletAppearance.dark.rawValue)
                        }
                        #if SPYDER_MESSENGER_V2
                        NavigationLink(sidText("Редактировать локальный профиль", "Edit local profile")) { SpiderLocalProfileSettings() }
                        NavigationLink(sidText("Конфиденциальность переписки", "Conversation privacy")) { SpiderConversationPrivacySettings() }
                        #endif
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
    }
}

struct SpyderWalletIdentityContent: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var identity: String?
    @State private var pairingDeviceKey = ""
    @State private var pairingTemplate = ""
    @State private var pairingGenesis = ""
    @State private var pairingController = ""
    @State private var pairingResponse = ""
    @State private var pairingBusy = false
    @State private var nickname = ""
    @State private var status: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
                Label(sidText("Криптографическая личность", "Cryptographic identity"), systemImage: "fingerprint")
                    .font(.headline)
                Text("Spyder ID").font(.subheadline).foregroundStyle(WalletTheme.secondary)
                if let identity {
                    VStack(alignment: .leading, spacing: 12) {
                            Text(sidText("Криптографический ID", "Cryptographic ID")).font(.headline)
                            Text(identity).font(.footnote.monospaced()).textSelection(.enabled)
                            Divider()
                            TextField(sidText("Локальная метка", "Local label"), text: $nickname).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(sidText("Сохранить метку", "Save label")) {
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
                    Button { unlock() } label: { Label(sidText("Показать ID", "Show ID"), systemImage: "faceid") }
                        .buttonStyle(SpyderActionButtonStyle()).disabled(!wallet.unlocked)
                }
                Text(SpyderMessengerCutoverPolicy.candidate ? sidText("Spider ID восстанавливается из 24 слов. Публичное имя подтверждается сетью; локальная метка не меняет это имя.", "Spider ID is recovered from 24 words. The public name is verified by the network; the local label does not change it.") : sidText("ID восстанавливается из основной seed-фразы из 24 слов. Локальная метка не является глобальным username.", "The ID derives from the primary 24-word recovery phrase. The local label is not a global username."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let status { Text(status).font(.footnote).foregroundStyle(WalletTheme.secondary) }
        }.padding(18).modifier(SpyderCardSurface()).foregroundStyle(WalletTheme.ink)
        .onChange(of: wallet.identitySessionEpoch) { _, _ in if !wallet.unlocked || phase != .active { reset() } }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
        .onDisappear { reset() }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func unlock() {
        guard wallet.unlocked else { return }
        let epoch = wallet.identitySessionEpoch
        Task { @MainActor in
            let context = LAContext(); defer { context.invalidate() }
            do {
                let prepared = try await SpyderPersonalSetup.shared.prepare(accounts: wallet.accounts.map(\.id), context: context)
                guard wallet.unlocked, phase == .active, wallet.identitySessionEpoch == epoch, !Task.isCancelled else { return }
                wallet.refreshIdentityBinding()
                let id = prepared.binding.identityID
                identity = id; pairingDeviceKey = IdentityConsensusPairing.deviceKey(prepared.certificate); nickname = UserDefaults.standard.string(forKey: "spyder.identity.localname.v1." + id) ?? ""; status = nil
            } catch { status = error.localizedDescription }
        }
    }

    private func signPairing(_ expected: String) {
        guard wallet.unlocked, !pairingBusy else { return }; pairingBusy = true
        let template = pairingTemplate, genesis = pairingGenesis, controller = pairingController
        Task { @MainActor in
            defer { pairingBusy = false }
            do {
                let response = try await PersonalIdentityStore.consensusPairingRequest(role: .wallet, template: template, expectedGenesis: genesis, expectedController: controller, expectedIdentity: expected)
                guard wallet.unlocked, phase == .active, identity == expected else { return }
                pairingResponse = response; status = "Signed request only. Approve on Root and verify certified state."
            } catch { if identity == expected { status = error.localizedDescription } }
        }
    }
    private func reset() { identity = nil; nickname = ""; status = nil; pairingDeviceKey = ""; pairingTemplate = ""; pairingGenesis = ""; pairingController = ""; pairingResponse = "" }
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

@MainActor private struct SpiderConversationPrivacySettings: View {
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
@MainActor private struct SpiderLocalProfileSettings: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var loadedEpoch: UUID?
    @State private var loadedAccount: String?
    @State private var status = ""
    private var current: Bool { phase == .active && access.unlocked && loadedEpoch == access.identitySessionEpoch && loadedAccount == access.identityTicket?.rootAccountID && loadedAccount != nil }
    var body: some View {
        Form {
            Section {
                TextField(sidText("Имя", "Name"), text: $profile.name).textContentType(.name)
                TextField(sidText("О себе", "About"), text: $profile.bio, axis: .vertical).lineLimit(2...4)
                Button(sidText("Сохранить на устройстве", "Save on this device")) { save() }.disabled(!current || profile.name.count > 40 || profile.bio.count > 160)
                if !status.isEmpty { Text(status).font(.footnote) }
            } footer: { Text(sidText("Имя и описание пока не публикуются в сети. Это не меняет подтверждённый домен .spyder.", "Name and bio are not published to the network yet. This does not change your certified .spyder name.")) }
        }.disabled(!current).navigationTitle(sidText("Локальный профиль", "Local profile")).navigationBarTitleDisplayMode(.inline)
        .task(id: access.identitySessionEpoch) { load() }
        .onChange(of: phase) { _, value in if value != .active { clear() } else { load() } }
        .onDisappear { clear() }
    }
    private func clear() { loadedEpoch = nil; loadedAccount = nil; profile = .init(); status = "" }
    private func load() {
        clear(); guard phase == .active, let ticket = access.identityTicket else { return }
        if let data = UserDefaults.standard.data(forKey: SpiderGenesisPolicy.profileKey(account: ticket.rootAccountID)) {
            guard let saved = try? JSONDecoder().decode(SpiderGenesisPolicy.Profile.self, from: data) else { return }
            profile = saved
        }
        loadedAccount = ticket.rootAccountID; loadedEpoch = access.identitySessionEpoch
    }
    private func save() {
        guard current, let account = loadedAccount, profile.name.count <= 40, profile.bio.count <= 160 else { return }
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        do { UserDefaults.standard.set(try JSONEncoder().encode(profile), forKey: SpiderGenesisPolicy.profileKey(account: account)); status = sidText("Сохранено локально", "Saved locally") }
        catch { status = sidText("Не удалось сохранить", "Could not save") }
    }
}
