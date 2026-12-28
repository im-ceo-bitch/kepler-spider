import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpyderCore
import LocalAuthentication

private enum SetupStep { case start, authentication, securityRecovery, consent, backup, verify, importWallet, keychain, qr, complete, personalize }

struct WalletOnboardingView: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    private let isAddingAccount: Bool
    private let onComplete: (() -> Void)?

    init(isAddingAccount: Bool = false, onComplete: (() -> Void)? = nil) {
        self.isAddingAccount = isAddingAccount
        self.onComplete = onComplete
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var capturing = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.termsKey) private var acceptedTerms = ""
    @State private var legalDocument: SpiderLegalDocument?
    @State private var authMethod: SpyderBrowserAuthMethod?
    @State private var entryIntent: SpyderEntryIntent = .create
    @State private var consentAction: SpyderEntryAction?
    @State private var consentReturn: SetupStep = .authentication
    @State private var showExistingKeyWarning = false
    @State private var preparedBinding: SpyderPersonalBinding?
    @State private var preparedEpoch: UUID?
    @State private var step: SetupStep = .start
    @State private var identityImport = false
    @State private var identityEligible = false
    @State private var identityConnected = false
    @State private var identityBusy = false
    @State private var identityStatus = ""
    @State private var identityJob: Task<Void, Never>?
    @State private var identityContext: LAContext?
    @State private var showRecoveryOptions = false
    @State private var phrase = ""
    @State private var recovery = RecoveryInputModel()
    @State private var importIssue: String?
    @State private var showImportedWords = false
    @State private var challenge: RecoveryChallenge?
    @State private var walletName = ""
    @State private var cloudAttempt = UUID()
    @State private var answers = ["", "", ""]
    @State private var confirmOffline = false
    @State private var reveal = false
    @State private var hasShownPhrase = false
    @State private var testPhraseOnly = false
    @State private var showCopyWarning = false
    @State private var cloudBusy = false
    @State private var cloudFailure: String?

    @FocusState private var focusedImport: Int?

    private var words: [String] { phrase.split(separator: " ").map(String.init) }
    private var isVerified: Bool { challenge?.verifies(answers, words: words) == true }
    private var protectsWords: Bool {
        step == .importWallet || step == .backup || step == .verify
    }
    private var importPhrase: String? {
        recovery.candidate(hasInputIssue: importIssue != nil, requiredCount: 24)
    }
    private var isValidImport: Bool {
        guard let phrase = importPhrase else { return false }
        return recovery.count == 24 && (try? WalletVault.canonicalPhrase(phrase)) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if step != .start && step != .complete && step != .personalize && !cloudBusy {
                    SpyderNavigationButton(symbol: "chevron.left", label: "Назад") { goBack() }
                        .accessibilityIdentifier("entry.back")
                } else if step == .start && isAddingAccount {
                    SpyderNavigationButton(symbol: "xmark", label: "Закрыть") { dismiss() }
                }
                Text(verbatim: "Spyder ID")
                    .font(.headline)
                Spacer()
                switch step {
                case .backup: stepLabel("01 / 02")
                case .verify: stepLabel("02 / 02")
                default: EmptyView()
                }
                if step == .start || step == .authentication || step == .securityRecovery { SpiderLanguageMenu(language: $language) }
            }
            .foregroundStyle(WalletTheme.ink)
            .frame(minHeight: 48)
            .padding(.horizontal, WalletTheme.pageInset)
            Divider()

            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        switch step {
                        case .start:
                            if isAddingAccount { welcome } else { universalWelcome }
                        case .authentication: authenticationChoices
                        case .securityRecovery: recoveryChoices
                        case .consent: consentPage
                        case .personalize: personalization
                        case .backup: backup
                        case .verify: verification
                        case .importWallet: importFlow
                        case .keychain: keychainRecovery
                        case .qr: EmptyView()
                        case .complete: completion
                        }
                    }
                    .frame(minHeight: step == .start ? max(0, viewport.size.height - 48) : nil, alignment: .top)
                    .frame(maxWidth: 540)
                    .padding(.horizontal, WalletTheme.pageInset)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                }
                .scrollDismissesKeyboard(.interactively)
                .id(step)
            }
        }
        .background(WalletTheme.canvas.ignoresSafeArea())
        .sheet(item: $legalDocument) { document in
            NavigationStack { SpiderLegalView(document: document).toolbar { ToolbarItem(placement: .confirmationAction) { Button(sidText("Готово", "Done")) { legalDocument = nil } } } }
        }
        .sheet(item: $authMethod) { method in
            SpyderBrowserAuthView(method: method, termsAccepted: termsAccepted) {
                authMethod = nil
                entryIntent = .existing; step = .securityRecovery
            }
        }
        .confirmationDialog(sidText("На устройстве есть сохранённый ID", "A saved ID exists on this device", "Qurilmada saqlangan ID mavjud"),
                            isPresented: $showExistingKeyWarning, titleVisibility: .visible) {
            Button(sidText("Восстановить существующий", "Restore existing ID", "Mavjud ID ni tiklash")) {
                entryIntent = .existing; step = .securityRecovery
            }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        } message: {
            Text(sidText("Восстанови сохранённый ID вместо создания нового. Мы не заменяем существующие ключи.", "Restore the saved ID instead of creating a new one. Existing keys are never replaced.", "Yangi ID yaratish o‘rniga saqlangan ID ni tiklang. Mavjud kalitlar almashtirilmaydi."))
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.27), value: step)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                access.cancelStoredRecovery()
                identityJob?.cancel(); identityContext?.invalidate(); identityJob = nil; identityBusy = false
                reveal = false; focusedImport = nil; showCopyWarning = false; showImportedWords = false
                if step == .backup || step == .verify { answers = ["", "", ""]; step = .backup }
                if step == .importWallet { recovery.reset(count: recovery.count); importIssue = nil; testPhraseOnly = false }
                if step == .keychain { testPhraseOnly = false }
                if step == .start { showRecoveryOptions = false }
                authMethod = nil
                consentAction = nil
                if step == .consent { step = consentReturn }
                if step == .complete || step == .personalize {
                    identityConnected = false; preparedBinding = nil; preparedEpoch = nil
                    step = .complete
                }
                if cloudBusy { cloudAttempt = UUID(); cloudBusy = false }
            }
        }
        .onAppear {
            capturing = UIScreen.main.isCaptured
            if !isAddingAccount, access.finishingSetup, access.unlocked, step == .start {
                finishLocalSetup()
            }
        }
        .onDisappear { identityJob?.cancel(); identityContext?.invalidate(); access.cancelStoredRecovery() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, step == .complete, identityEligible, !identityConnected, identityStatus.isEmpty { connectIdentity() }
        }
        .alert("Безопасность Spider ID", isPresented: Binding(
            get: { access.errorMessage != nil },
            set: { if !$0 { access.errorMessage = nil } }
        )) {
            Button("Понятно", role: .cancel) { access.errorMessage = nil }
        } message: { Text(access.errorMessage ?? "") }
        .confirmationDialog("Копирование секретной фразы", isPresented: $showCopyWarning, titleVisibility: .visible) {
            Button("Скопировать на 45 секунд") {
                guard scenePhase == .active, step == .backup, reveal, !UIScreen.main.isCaptured else { return }
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: phrase]], options: [
                    .expirationDate: Date().addingTimeInterval(45), .localOnly: true
                ])
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
            }
        } message: {
            Text("Другие приложения могут прочитать буфер обмена. Предпочтительнее записать слова офлайн.")
        }
        .alert("iCloud Keychain", isPresented: Binding(get: { cloudFailure != nil }, set: { if !$0 { cloudFailure = nil } })) {
            Button("Понятно", role: .cancel) { cloudFailure = nil }
        } message: { Text(cloudFailure ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            capturing = UIScreen.main.isCaptured
            guard capturing, protectsWords else { return }
            reveal = false; showImportedWords = false; showCopyWarning = false; focusedImport = nil
            if step == .verify { answers = ["", "", ""]; step = .backup }
        }
        .accessibilityHidden(protectsWords && (scenePhase != .active || capturing))
        .allowsHitTesting(!(protectsWords && capturing))
        .overlay {
            if scenePhase != .active && (protectsWords || step == .keychain || step == .qr) {
                WalletTheme.canvas.ignoresSafeArea()
            } else if protectsWords && capturing {
                WalletTheme.canvas.ignoresSafeArea().overlay {
                    VStack(spacing: 16) {
                        Label(sidText("Останови запись или трансляцию экрана для работы с фразой.", "Stop screen recording or sharing to use recovery words.", "Tiklash so‘zlari uchun ekranni yozish yoki ulashishni to‘xtating."), systemImage: "lock.fill")
                        Button(sidText("Назад", "Back", "Orqaga")) { goBack() }
                            .buttonStyle(SpyderActionButtonStyle(.secondary))
                    }.padding(WalletTheme.pageInset)
                }
            }
        }
    }

    private var termsAccepted: Bool { isAddingAccount || acceptedTerms == SpiderGenesisPolicy.legalVersion }

    private var universalWelcome: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 24)
            Image("SpyderLaunchLogo").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 74, height: 74).foregroundStyle(WalletTheme.contrast)
                .frame(width: 112, height: 112)
                .background(WalletTheme.accent, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                .accessibilityHidden(true)
            Text(verbatim: "spyder.").font(.largeTitle.weight(.semibold))
            Text(sidText("Всё твоё. Только твоё.", "Everything yours. Only yours.", "Hammasi seniki. Faqat seniki."))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Твоя цифровая личность и твоё персональное пространство.", "Your digital identity and your personal space.", "Raqamli shaxsiyating va shaxsiy makoning."))
                .foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
            Spacer(minLength: 24)
            Button(sidText("Создать Spyder ID", "Create Spyder ID", "Spyder ID yaratish")) {
                entryIntent = .create; step = .authentication
            }.buttonStyle(SpyderActionButtonStyle())
                .accessibilityIdentifier("entry.create")
            Button(sidText("У меня уже есть Spyder ID", "I already have a Spyder ID", "Menda Spyder ID bor")) {
                entryIntent = .existing; step = .authentication
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                .accessibilityIdentifier("entry.existing")
            legalLinks
        }.foregroundStyle(WalletTheme.ink).frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private var authenticationChoices: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(entryIntent == .create
                 ? sidText("Твоя цифровая личность", "Your digital identity", "Raqamli shaxsiyating")
                 : sidText("С возвращением", "Welcome back", "Qaytganing bilan"))
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Выбери способ доступа к Spyder.", "Choose how to access Spyder.", "Spyderga kirish usulini tanlang."))
                .foregroundStyle(WalletTheme.secondary)
            if SpyderUniversalAuthConfiguration.methods.isEmpty {
                if entryIntent == .create {
                    localCreateChoice(primary: true)
                } else {
                    recoverAccess(primary: true)
                }
                Divider()
                Text(sidText("Отдельный вход на сайт", "Separate website sign-in", "Saytga alohida kirish"))
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Text(sidText("Эти способы открывают веб-аккаунт. Для переписки на этом устройстве потребуется локальный ключ.", "These methods access the web account. Chats on this device require a local key.", "Bu usullar veb-akkauntni ochadi. Yozishmalar uchun ushbu qurilmadagi kalit kerak."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            }
            VStack(spacing: 10) {
                ForEach(SpyderBrowserAuthMethod.allCases) { method in
                    Button { request(.browser(method)) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: method.symbol).font(.title3).frame(width: 24).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(method.title).font(.headline)
                                if method == .email {
                                    Text(sidText("Одноразовый код", "One-time code", "Bir martalik kod")).font(.caption)
                                } else if method == .passkey {
                                    Text(sidText("Passkey / подтверждение доступа", "Passkey / verify access", "Passkey / kirishni tasdiqlash")).font(.caption)
                                }
                                if !SpyderUniversalAuthConfiguration.methods.contains(method) {
                                    Text(sidText("Веб-вход отдельно", "Website sign-in separately", "Saytga alohida kirish"))
                                        .font(.caption)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.footnote).accessibilityHidden(true)
                        }.padding(.vertical, 6)
                    }.buttonStyle(SpyderActionButtonStyle(method == .passkey && SpyderUniversalAuthConfiguration.methods.contains(method) ? .primary : .secondary))
                        .accessibilityIdentifier("entry.auth.\(method.rawValue)")
                }
            }
            Divider()
            if entryIntent == .create && !SpyderUniversalAuthConfiguration.methods.isEmpty {
                localCreateChoice(primary: false)
            }
            if entryIntent == .create || !SpyderUniversalAuthConfiguration.methods.isEmpty {
                recoverAccess(primary: false)
            }
            legalLinks
        }.foregroundStyle(WalletTheme.ink)
    }

    private func recoverAccess(primary: Bool) -> some View {
        Button(sidText("Восстановить доступ", "Recover access", "Kirishni tiklash")) {
            step = .securityRecovery
        }.buttonStyle(SpyderActionButtonStyle(primary ? .primary : .tertiary))
            .accessibilityIdentifier("entry.recovery")
    }

    private func localCreateChoice(primary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { request(.localCreate) } label: {
                Label(sidText("Создать на этом устройстве", "Create on this device", "Shu qurilmada yaratish"), systemImage: "iphone")
            }.buttonStyle(SpyderActionButtonStyle(primary ? .primary : .secondary))
                .accessibilityIdentifier("entry.localCreate")
            Text(sidText("Бесплатно, без email и обязательной записи 24 слов. Это локальный ID до подтверждённой привязки к сервису.", "Free, without email or mandatory recovery words. This is a local ID until a verified service link is available.", "Bepul, email va 24 so‘zni yozib olish shart emas. Xizmatga tasdiqlangan bog‘lanishgacha bu mahalliy ID."))
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }
    }

    private var recoveryChoices: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(sidText("Безопасность и восстановление", "Security & Recovery", "Xavfsizlik va tiklash"))
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Восстанови существующий ID, не создавая новую личность.", "Restore your existing ID without creating a new identity.", "Yangi ID yaratmasdan mavjud ID ni tiklang."))
                .foregroundStyle(WalletTheme.secondary)
            Button { request(.storedKey) } label: {
                Label(sidText("Восстановить из Keychain", "Restore from Keychain", "Keychain orqali tiklash"), systemImage: "key.horizontal")
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                .accessibilityIdentifier("entry.keychain")
            Button { request(.recoveryWords) } label: {
                Label(sidText("Восстановить по 24 словам", "Restore with 24 words", "24 so‘z bilan tiklash"), systemImage: "text.word.spacing")
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                .accessibilityIdentifier("entry.recoverWords")
            Button { request(.browser(.passkey)) } label: {
                Label(sidText("Passkey", "Passkey", "Passkey"), systemImage: "person.badge.key")
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
            Text(sidText("Веб-вход не восстанавливает приватные ключи. Для защищённых данных нужен существующий ключ или настроенная криптографическая процедура восстановления.", "Web sign-in does not recover private keys. Protected data requires an existing key or configured cryptographic recovery.", "Veb-kirish maxfiy kalitlarni tiklamaydi. Himoyalangan ma’lumotlar uchun mavjud kalit yoki sozlangan kriptografik tiklash kerak."))
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.foregroundStyle(WalletTheme.ink)
    }

    private var legalLinks: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                termsLink; privacyLink
            }
            VStack(spacing: 0) { termsLink; privacyLink }
        }.font(.footnote.weight(.medium)).foregroundStyle(WalletTheme.secondary)
            .frame(maxWidth: .infinity)
    }
    private var termsLink: some View {
        Button { legalDocument = .terms } label: {
            Text(sidText("Условия", "Terms", "Shartlar")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("entry.terms")
    }
    private var privacyLink: some View {
        Button { legalDocument = .privacy } label: {
            Text(sidText("Конфиденциальность", "Privacy", "Maxfiylik")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("entry.privacy")
    }
    private var consentPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(sidText("Перед началом", "Before you start", "Boshlashdan oldin")).font(.largeTitle.bold())
            Text(sidText("Ознакомься с условиями и политикой конфиденциальности. Согласие требуется только перед выполнением выбранного действия.", "Review the terms and privacy policy. Consent is required before the selected action.", "Shartlar va maxfiylik siyosatini o‘qing. Rozilik tanlangan amal oldidan talab qilinadi.")).foregroundStyle(WalletTheme.secondary)
            legalLinks
            Button(sidText("Принимаю условия и продолжаю", "Accept terms and continue", "Shartlarni qabul qilib davom etish")) {
                guard let action = consentAction, scenePhase == .active, !access.hasWallet else { return }
                acceptedTerms = SpiderGenesisPolicy.legalVersion
                consentAction = nil; step = consentReturn
                perform(action)
            }.buttonStyle(SpyderActionButtonStyle())
                .accessibilityIdentifier("entry.acceptTerms")
            Button(sidText("Назад", "Back", "Orqaga")) { goBack() }.buttonStyle(SpyderActionButtonStyle(.tertiary))
        }.foregroundStyle(WalletTheme.ink)
    }

    private func request(_ action: SpyderEntryAction) {
        guard !access.hasWallet, scenePhase == .active else { return }
        guard entryIntent.permits(action) else { return }
        if !termsAccepted {
            consentAction = action; consentReturn = step; step = .consent
        } else { perform(action) }
    }
    private func perform(_ action: SpyderEntryAction) {
        guard termsAccepted, !access.hasWallet, scenePhase == .active, entryIntent.permits(action) else { return }
        switch action {
        case .browser(let method): authMethod = method
        case .localCreate:
            access.refreshRecoveryOptions()
            do {
                if access.recoverableWalletIDs.isEmpty, try SpyderPersonalBinding.read() == nil,
                   !SpyderIDRepository.hasVault(), !SpyderIDRepository.hasLegacyVault() { create() }
                else { showExistingKeyWarning = true }
            } catch {
                showExistingKeyWarning = true
            }
        case .storedKey:
            access.refreshRecoveryOptions(); step = .keychain
        case .recoveryWords:
            identityImport = true; recovery.reset(count: 24); step = .importWallet
        }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 20)
            Image("SpyderLaunchLogo")
                .renderingMode(.template).resizable().scaledToFit().frame(width: 82, height: 82)
                .foregroundStyle(WalletTheme.contrast)
                .frame(width: 112, height: 112)
                .background(WalletTheme.accent, in: RoundedRectangle(cornerRadius: 30))
                .accessibilityHidden(true)
            Text(verbatim: "spyder.").font(.largeTitle.weight(.semibold))
            Text("Всё твоё. Только твоё.").font(.title2.weight(.semibold))
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text("Твоя цифровая личность, защищённые чаты и личные данные в одном месте.").font(.subheadline).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
            Spacer(minLength: 24)
            Button("Создать Spider ID") { create() }.buttonStyle(SpyderActionButtonStyle()).disabled(!termsAccepted)
            Button("Восстановить Spider ID · 24 слова") { identityImport = true; recovery.reset(count: 24); step = .importWallet }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(!termsAccepted)
            DisclosureGroup(isExpanded: $showRecoveryOptions) {
                VStack(spacing: 8) {
                    Button("Восстановить из Keychain") { access.refreshRecoveryOptions(); step = .keychain }
                        .buttonStyle(SpyderActionButtonStyle(.secondary))
                }.padding(.top, 8)
            } label: {
                Text("Другие способы восстановления").font(.subheadline.weight(.medium))
                    .frame(minHeight: 44, alignment: .leading)
            }
            .tint(WalletTheme.ink)
            .padding(.horizontal, 12)
            .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
            .disabled(!termsAccepted)
            if !isAddingAccount {
                Button {
                    acceptedTerms = termsAccepted ? "" : SpiderGenesisPolicy.legalVersion
                } label: {
                    Label(sidText("Принимаю условия использования и подтверждаю ознакомление с политикой конфиденциальности", "I accept the Terms of Use and acknowledge the Privacy Policy"), systemImage: termsAccepted ? "checkmark.square.fill" : "square")
                        .font(.subheadline).multilineTextAlignment(.leading).frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityAddTraits(termsAccepted ? .isSelected : [])
                HStack {
                    Button(sidText("Условия", "Terms")) { legalDocument = .terms }
                    Spacer()
                    Button(sidText("Конфиденциальность", "Privacy")) { legalDocument = .privacy }
                }.font(.subheadline).frame(minHeight: 44)
                Text(sidText("Без настроенного восстановления потеря телефона может означать потерю доступа к Spider ID.", "Without recovery, losing your phone may mean losing access to your Spider ID."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            Label("Ключи хранятся на устройстве", systemImage: "lock")
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.foregroundStyle(WalletTheme.ink).frame(maxWidth: .infinity)
    }

    private var keychainRecovery: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Восстановление из Keychain", subtitle: "Выбери сохранённый ключ. Вход выполнится только после Face ID или кода iPhone.")
            if access.recoverableWalletIDs.isEmpty {
                Text("Локальные ключи не найдены. Используй фразу восстановления Spider ID.")
                    .foregroundStyle(WalletTheme.secondary)
            }
            ForEach(Array(access.recoverableWalletIDs.enumerated()), id: \.element) { index, id in
                Button {
                    Task { @MainActor in
                        guard step == .keychain, scenePhase == .active else { return }
                        if !isAddingAccount {
                            do {
                                if let binding = try SpyderPersonalBinding.read(), binding.accountID != id {
                                    access.errorMessage = sidText("Этот ключ не связан с текущим ID. Выбери связанный ключ.", "This key is not linked to this ID. Select the linked key.", "Bu kalit ushbu ID bilan bog‘lanmagan. Bog‘langan kalitni tanlang.")
                                    return
                                }
                            } catch {
                                access.errorMessage = sidText("Не удалось проверить привязку ID. Данные не изменены.", "Could not verify the ID binding. Data is unchanged.", "ID bog‘lanishi tekshirilmadi. Ma’lumotlar o‘zgarmadi.")
                                return
                            }
                        }
                        if await access.restoreStoredAccount(id), step == .keychain { finishLocalSetup() }
                    }
                } label: {
                    Label(id == WalletVault.legacyID ? sidText("Основной Spider ID", "Primary Spider ID", "Asosiy Spider ID") : sidText("Сохранённый Spider ID \(index + 1) · \(id.prefix(6))", "Saved Spider ID \(index + 1) · \(id.prefix(6))", "Saqlangan Spider ID \(index + 1) · \(id.prefix(6))"), systemImage: "key.horizontal")
                }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(access.recoveringStoredWallet || cloudBusy)
            }
            if access.recoveringStoredWallet { ProgressView() }
            Button("Обновить список") { access.refreshRecoveryOptions() }
                .buttonStyle(SpyderActionButtonStyle(.tertiary)).disabled(access.recoveringStoredWallet || cloudBusy)
        }.foregroundStyle(WalletTheme.ink)
    }

    private var backup: some View {
        VStack(alignment: .leading, spacing: 19) {
            heading("Фраза восстановления", subtitle: "Запиши слова на бумаге в правильном порядке. Они нужны для восстановления Spider ID.")
            Label("24 слова · Spyder ID", systemImage: "key.horizontal").font(.subheadline)
            ProgressView(value: 0.5).tint(WalletTheme.accent)
            WalletCard {
                VStack(spacing: 14) {
                    HStack {
                        Label("Фраза восстановления", systemImage: "key.horizontal")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Image(systemName: reveal ? "eye" : "eye.slash")
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(WalletTheme.ink)
                    if reveal {
                        wordGrid(words)
                            .transition(.opacity)
                            .privacySensitive()
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 28))
                            Text("Слова скрыты")
                                .font(.system(size: 14))
                        }
                        .foregroundStyle(WalletTheme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 180)
                    }
                    Button(reveal ? sidText("Скрыть слова", "Hide words") : sidText("Показать слова", "Show words")) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { reveal.toggle(); if reveal { hasShownPhrase = true } }
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(WalletTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            if reveal {
                Button { showCopyWarning = true } label: {
                    Label("Копировать слова (45 секунд)", systemImage: "doc.on.doc")
                        .font(.system(size: 14, weight: .medium))
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
            Label("Никому не отправляй фразу. Скриншоты и обычные заметки не защищают твои секретные данные.", systemImage: "exclamationmark.shield")
                .font(.footnote)
                .foregroundStyle(WalletTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button { confirmOffline.toggle() } label: {
                HStack(spacing: 12) {
                    Image(systemName: confirmOffline ? "checkmark.square.fill" : "square")
                        .font(.title3)
                    Text("Я сохранил фразу восстановления")
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(WalletTheme.ink)
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasShownPhrase)
            .accessibilityLabel("Я сохранил фразу восстановления")
            .accessibilityValue(confirmOffline ? sidText("Подтверждено", "Confirmed") : sidText("Не подтверждено", "Not confirmed"))
            .accessibilityHint("Нужно подтвердить, чтобы перейти к проверке трёх слов")
            Button { reveal = false; answers = ["", "", ""]; step = .verify } label: {
                Text("Продолжить").spyderPrimaryButton()
            }
            .disabled(!confirmOffline)
            .opacity(confirmOffline ? 1 : 0.45)
            .buttonStyle(.plain)
        }
    }

    private var verification: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProgressView(value: 1.0).tint(WalletTheme.accent)
            heading("Проверим твою фразу", subtitle: "Выбери три правильных слова. Вводить всю фразу заново не нужно.")
            if let challenge {
                ForEach(challenge.positions.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(sidText("Слово №\(challenge.positions[index] + 1)", "Word #\(challenge.positions[index] + 1)", "\(challenge.positions[index] + 1)-so‘z")).font(.headline)
                        HStack(spacing: 8) {
                            ForEach(challenge.choices[index], id: \.self) { choice in
                                Button { answers[index] = choice } label: {
                                    Text(choice).font(.subheadline.weight(.medium))
                                        .foregroundStyle(answers[index] == choice ? WalletTheme.contrast : WalletTheme.ink)
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .background(answers[index] == choice ? WalletTheme.accent : WalletTheme.surface,
                                                    in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain)
                                    .accessibilityAddTraits(answers[index] == choice ? .isSelected : [])
                            }
                        }
                    }
                }
            }
            if answers.allSatisfy({ !$0.isEmpty }) {
                Label(isVerified ? sidText("Фраза подтверждена", "Phrase confirmed") : sidText("Проверь выбранные слова", "Check selected words"),
                      systemImage: isVerified ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(isVerified ? Color.green : WalletTheme.secondary).font(.subheadline)
            }
            Button {
                guard isVerified else { return }
                if access.savePhrase(phrase) { finishLocalSetup() }
            } label: { Text("Создать Spider ID") }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!isVerified)
        }.foregroundStyle(WalletTheme.ink).privacySensitive()
    }

    private var importFlow: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading("Восстановить Spider ID", subtitle: "Вставь всю фразу или введи 24 слова вручную.")
            Label("24 слова · Spider ID", systemImage: "key.horizontal").font(.subheadline)
            ProgressView(value: Double(recovery.filled), total: Double(recovery.count))
                .tint(WalletTheme.accent)
                .accessibilityLabel("Заполнение фразы восстановления")
                .accessibilityValue(sidText("\(recovery.filled) из \(recovery.count)", "\(recovery.filled) of \(recovery.count)", "\(recovery.count) tadan \(recovery.filled) ta"))
            Button {
                // Explicit user action: never read the pasteboard on view appearance.
                guard scenePhase == .active, !UIScreen.main.isCaptured else { return }
                if let text = UIPasteboard.general.string { pastePhrase(text) }
                else { importIssue = sidText("В буфере нет текста. Введи слова или повтори вставку.", "No text on the clipboard. Enter the words or paste again.", "Buferda matn yo‘q. So‘zlarni kiriting yoki qayta joylashtiring.") }
            } label: { Label("Вставить из буфера обмена", systemImage: "doc.on.clipboard") }
                .buttonStyle(SpyderActionButtonStyle(.secondary))
            if showImportedWords {
                wordGrid(recovery.fields.map { $0.isEmpty ? "—" : $0 }).privacySensitive()
            } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
                ForEach(recovery.fields.indices, id: \.self) { index in
                    HStack(spacing: 6) {
                        Text("\(index + 1).").font(.caption.monospacedDigit()).foregroundStyle(WalletTheme.secondary)
                        SecureField("", text: Binding(get: {
                            recovery.fields.indices.contains(index) ? recovery.fields[index] : ""
                        }, set: { value in updateWord(value, at: index) }))
                            .font(.subheadline.weight(.medium))
                            .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                            .keyboardType(.asciiCapable).textContentType(nil)
                            .submitLabel(index == recovery.count - 1 ? .done : .next)
                            .focused($focusedImport, equals: index)
                            .onSubmit { advance(after: index) }
                            .accessibilityLabel(sidText("Слово №\(index + 1)", "Word #\(index + 1)", "\(index + 1)-so‘z"))
                            .privacySensitive()
                    }.padding(.horizontal, 10).frame(minHeight: 46)
                        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            }
            Button {
                focusedImport = nil; showImportedWords.toggle()
            } label: { Label(showImportedWords ? sidText("Скрыть слова и редактировать", "Hide words and edit") : sidText("Показать введённые слова", "Show entered words"), systemImage: showImportedWords ? "eye.slash" : "eye") }
                .buttonStyle(SpyderActionButtonStyle(.tertiary))
            HStack {
                Text(sidText("Заполнено \(recovery.filled) из \(recovery.count)", "Filled \(recovery.filled) of \(recovery.count)", "\(recovery.count) tadan \(recovery.filled) ta to‘ldirildi")).font(.caption).foregroundStyle(WalletTheme.secondary)
                Spacer()
                Button("Очистить") { recovery.reset(count: recovery.count); importIssue = nil; focusedImport = nil; showImportedWords = false }
                    .font(.subheadline).foregroundStyle(WalletTheme.accentText).frame(minHeight: 44)
            }
            if let importIssue { Label(importIssue, systemImage: "exclamationmark.circle").font(.footnote).foregroundStyle(.red) }
            else if recovery.completePhrase != nil {
                Label(isValidImport ? sidText("Фраза действительна", "Phrase is valid") : sidText("Проверь слова и их порядок", "Check the words and order"),
                      systemImage: isValidImport ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(isValidImport ? Color.green : Color.red)
            }
            Label("Дополнительная парольная фраза BIP-39 пока не поддерживается.", systemImage: "info.circle")
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
            Text("Используйте отдельную фразу восстановления Spider ID. Не вводите фразы от финансовых сервисов.")
                .font(.footnote.weight(.semibold))
            Button {
                guard scenePhase == .active, !UIScreen.main.isCaptured, !cloudBusy,
                      let phrase = importPhrase, isValidImport, !access.hasWallet || isAddingAccount else { return }
                focusedImport = nil
                guard isAddingAccount || canImportRoot(phrase) else { return }
                if access.savePhrase(phrase) { finishLocalSetup() }
            } label: { Text("Восстановить") }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!isValidImport || cloudBusy)
        }.foregroundStyle(WalletTheme.ink).privacySensitive()
    }

    // savePhrase allocates a fresh account when the primary key already exists.
    // Do not activate an account that the persisted root would subsequently reject.
    private func canImportRoot(_ phrase: String) -> Bool {
        do {
            guard let binding = try SpyderPersonalBinding.read() else { return true }
            if WalletVault.exists(id: binding.accountID) {
                access.errorMessage = sidText("Ключ этого ID уже сохранён. Вернись и выбери восстановление из Keychain.", "This ID already has a key. Go back and restore it from Keychain.", "Bu ID kaliti saqlangan. Ortga qaytib, Keychain orqali tiklang.")
                return false
            }
            guard binding.accountID == WalletVault.legacyID,
                  try PersonalIdentity.identityID(phrase) == binding.identityID else { throw SpyderIDFailure.identityMismatch }
            return true
        } catch {
            access.errorMessage = sidText("Не удалось сопоставить фразу с сохранённым ID. Ключи не изменены. Проверь слова или обратись в поддержку.", "The phrase could not be matched to the saved ID. Keys are unchanged. Check the words or contact support.", "Ibora saqlangan ID ga mos kelmadi. Kalitlar o‘zgarmadi. So‘zlarni tekshiring yoki yordam xizmatiga murojaat qiling.")
            return false
        }
    }

    private func pastePhrase(_ text: String) {
        if identityImport && RecoveryInputModel.tokens(text).count != 24 {
            importIssue = sidText("Для Spyder ID нужны все 24 слова.", "Spyder ID requires all 24 words."); return
        }
        guard recovery.paste(text) else {
            importIssue = sidText("Нужно ровно 24 английских слова без номеров.", "Enter exactly 24 English words without numbering.")
            return
        }
        focusedImport = nil; importIssue = nil
    }

    private func updateWord(_ value: String, at index: Int) {
        if RecoveryInputModel.tokens(value).count > 1 { pastePhrase(value); return }
        guard recovery.edit(value, at: index) else {
            importIssue = sidText("Используй английские буквы.", "Use English letters."); return
        }
        importIssue = nil
        if value.last?.isWhitespace == true && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { advance(after: index) }
    }

    private func advance(after index: Int) {
        focusedImport = index + 1 < recovery.count ? index + 1 : nil
    }

    private func finishLocalSetup() {
        identityEligible = !isAddingAccount
        identityStatus = ""; identityConnected = false; preparedBinding = nil; preparedEpoch = nil
        phrase = ""; challenge = nil; answers = ["", "", ""]
        recovery.reset(); focusedImport = nil; showImportedWords = false; walletName = access.activeAccountName
        step = .complete
        if identityEligible { connectIdentity() }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 20) {
            SpyderGenesisMark(progress: identityConnected ? 2 : 1)
            Text("Spyder Genesis").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(identityConnected
                 ? sidText("Локальная идентичность готова", "Local identity is ready", "Mahalliy ID tayyor")
                 : sidText("Настраиваем защищённую идентичность", "Setting up secure identity", "Himoyalangan ID sozlanmoqda"))
                .font(.title2.weight(.semibold))
            if isAddingAccount {
                Button(sidText("Готово", "Done", "Tayyor")) {
                    guard access.unlocked else { return }
                    access.finishSetup(); onComplete?()
                }.buttonStyle(SpyderActionButtonStyle())
            } else {
                SpyderGenesisStages(keyReady: access.hasWallet, identityReady: identityConnected,
                                    profileReady: false, spaceReady: false, working: identityBusy)
                if identityBusy {
                    ProgressView(sidText("Подтверждаем доступ…", "Confirming access…", "Kirish tasdiqlanmoqda…"))
                } else if !identityConnected {
                    Button(sidText("Повторить настройку", "Retry setup", "Sozlashni qayta urinish")) {
                        connectIdentity()
                    }.buttonStyle(SpyderActionButtonStyle())
                }
                if !identityStatus.isEmpty {
                    Text(identityStatus).font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                if identityConnected {
                    Button(sidText("Настроить профиль", "Set up profile", "Profilni sozlash")) {
                        guard currentPreparedBinding != nil else { return }
                        step = .personalize
                    }.buttonStyle(SpyderActionButtonStyle())
                }
                Text(sidText("Создание локального ID бесплатно. Регистрация имени и защищённая связь выполняются отдельно после подключения сети.", "Creating a local ID is free. Name registration and secure communication are separate steps after network setup.", "Mahalliy ID yaratish bepul. Ismni ro‘yxatdan o‘tkazish va himoyalangan aloqa tarmoq sozlangach alohida bajariladi."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(WalletTheme.ink)
    }

    private var currentPreparedBinding: SpyderPersonalBinding? {
        guard identityConnected, let binding = preparedBinding, let epoch = preparedEpoch,
              access.hasWallet, access.finishingSetup, access.unlocked,
              access.identitySessionEpoch == epoch, access.identityBinding == binding,
              (try? SpyderPersonalBinding.read()) == binding,
              access.accounts.contains(where: { $0.id == binding.accountID }) else { return nil }
        return binding
    }

    @ViewBuilder private var personalization: some View {
        if let binding = currentPreparedBinding {
            SpyderFirstProfileView(binding: binding, epoch: access.identitySessionEpoch,
                 createPersonalDraft: true, onComplete: {
                guard scenePhase == .active, currentPreparedBinding == binding else { return }
                // Do not clear the authoritative pending marker until chain proof.
                // Web-first and local-first service flows cannot grant chain ownership.
                UserDefaults.standard.set(binding.accountID, forKey: SpiderGenesisPolicy.pendingKey)
                UserDefaults.standard.set(binding.accountID, forKey: SpiderGenesisPolicy.deferredKey)
                access.finishSetup(); onComplete?()
            })
        } else {
            Button(sidText("Повторить проверку", "Verify again", "Qayta tekshirish")) {
                step = .complete; connectIdentity()
            }.buttonStyle(SpyderActionButtonStyle())
        }
    }

    private func connectIdentity() {
        guard identityEligible, !identityBusy, access.unlocked else { return }
        let accounts = access.accounts.map(\.id)
        let context = LAContext()
        identityContext = context
        identityBusy = true; identityStatus = ""
        identityJob = Task { @MainActor in
            defer { context.invalidate(); if !Task.isCancelled { identityBusy = false; identityContext = nil } }
            do {
                let prepared = try await SpyderPersonalSetup.shared.prepare(accounts: accounts, context: context)
                guard !Task.isCancelled, access.unlocked, scenePhase != .background, access.accounts.map(\.id) == accounts else { return }
                access.refreshIdentityBinding()
                guard access.identityBinding == prepared.binding, (try? SpyderPersonalBinding.read()) == prepared.binding else {
                    throw SpyderIDFailure.identityMismatch
                }
                preparedBinding = prepared.binding; preparedEpoch = access.identitySessionEpoch
                identityConnected = true
            } catch {
                if !Task.isCancelled { identityStatus = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func heading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey(title)).font(.largeTitle.bold()).foregroundStyle(WalletTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(LocalizedStringKey(subtitle)).font(.body).foregroundStyle(WalletTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepLabel(_ text: String) -> some View {
        Text(text).font(.caption.monospacedDigit())
            .tracking(1).foregroundStyle(WalletTheme.secondary)
    }

    private func wordGrid(_ words: [String]) -> some View {
        LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 120))], spacing: 9) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                HStack(spacing: 8) {
                    Text(String(format: "%02d", index + 1))
                        .font(.system(.footnote, design: .monospaced, weight: .medium))
                        .foregroundStyle(WalletTheme.secondary)
                    Text(word)
                        .font(.subheadline.weight(.medium))
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(WalletTheme.ink)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 11).padding(.vertical, 12)
                .background(WalletTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func create() {
        guard termsAccepted, !access.hasWallet || isAddingAccount else { return }
        do {
            let generated = try WalletVault.makeNewPhrase(wordCount: 24)
            if !isAddingAccount {
                if access.savePhrase(generated) { finishLocalSetup() }
                return
            }
            let decoys = try WalletVault.makeNewPhrase(wordCount: 24)
            guard let next = RecoveryChallenge(words: RecoveryInputModel.tokens(generated), decoys: RecoveryInputModel.tokens(decoys)) else {
                access.errorMessage = sidText("Не удалось подготовить проверку. Попробуйте ещё раз.", "Could not prepare the check. Try again."); return
            }
            phrase = generated; challenge = next
            answers = ["", "", ""]
            confirmOffline = false
            hasShownPhrase = false
            reveal = false
            step = .backup
        } catch {
            access.errorMessage = error.localizedDescription
        }
    }

    private func goBack() {
        switch step {
        case .backup:
            phrase = ""; challenge = nil
            reveal = false
            confirmOffline = false
            step = .start
        case .verify:
            answers = ["", "", ""]
            step = .backup
        case .importWallet:
            recovery.reset(); importIssue = nil; focusedImport = nil; showImportedWords = false
            testPhraseOnly = false
            step = isAddingAccount ? .start : .securityRecovery
        case .keychain, .qr:
            access.cancelStoredRecovery(); testPhraseOnly = false; step = isAddingAccount ? .start : .securityRecovery
        case .authentication: step = .start
        case .securityRecovery: step = .authentication
        case .consent: consentAction = nil; step = consentReturn
        case .start, .complete, .personalize: break
        }
    }
}

struct WalletUnlockView: View {
    @EnvironmentObject private var access: WalletAccess

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image("SpyderLaunchLogo")
                .resizable().scaledToFit()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
                .spyderReveal(0.05)
            Text("Spyder ID")
                .font(.title.bold())
                .foregroundStyle(WalletTheme.ink)
            Text(sidText("Твой Spyder ID заблокирован", "Your Spyder ID is locked"))
                .font(.body)
                .foregroundStyle(WalletTheme.secondary)
            Spacer()
            Button { access.unlock() } label: {
                Label("Разблокировать", systemImage: "faceid")
                    .spyderPrimaryButton()
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 25)
        }
        .frame(maxWidth: .infinity)
        .background(WalletTheme.canvas.ignoresSafeArea())
        .alert("Не удалось разблокировать", isPresented: Binding(
            get: { access.errorMessage != nil },
            set: { if !$0 { access.errorMessage = nil } }
        )) {
            Button("Понятно", role: .cancel) { access.errorMessage = nil }
        } message: { Text(access.errorMessage ?? "") }
    }
}
