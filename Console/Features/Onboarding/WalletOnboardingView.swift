import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpyderCore
import LocalAuthentication

private enum SetupStep { case start, chooseName, securityRecovery, consent, backup, verify, importWallet, keychain, complete }

@MainActor struct WalletOnboardingView: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Binding private var enrollment: SpyderEnrollmentRequest?
    private let isAddingAccount: Bool
    private let onComplete: (() -> Void)?

    init(isAddingAccount: Bool = false, enrollment: Binding<SpyderEnrollmentRequest?> = .constant(nil),
         onComplete: (() -> Void)? = nil) {
        self._enrollment = enrollment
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
    @State private var consentReturn: SetupStep = .chooseName
    @State private var username = ""
    @State private var setupPlan: SpyderSetupPlan = .resume
    @State private var showExistingKeyWarning = false
    @State private var preparedBinding: SpyderPersonalBinding?
    @State private var preparedEpoch: UUID?
    @State private var step: SetupStep = .start
    @State private var setupPhase: ScenePhase = .inactive
    @State private var identityEligible = false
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
    @State private var recoveryCheck: Task<Void, Never>?
    @State private var recoveryContext: LAContext?
    private var checkingRecovery: Bool { recoveryContext != nil }
    @State private var answers = ["", "", ""]
    @State private var confirmOffline = false
    @State private var reveal = false
    @State private var hasShownPhrase = false
    @State private var showCopyWarning = false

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
                if step != .start && step != .complete && !checkingRecovery {
                    SpyderNavigationButton(symbol: "chevron.left", label: sidText("Назад", "Back", "Orqaga")) { goBack() }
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
                if step == .start || step == .chooseName || step == .securityRecovery { SpiderLanguageMenu(language: $language) }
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
                        case .chooseName:
                            SpyderFirstProfileView(input: $username, linked: SpyderMessengerCutoverPolicy.nativeLinked) { plan in
                                guard step == .chooseName, entryIntent == .create else { return }
                                setupPlan = plan
                                request(.localCreate)
                            }
                        case .securityRecovery: recoveryChoices
                        case .consent: consentPage
                        case .backup: backup
                        case .verify: verification
                        case .importWallet: importFlow
                        case .keychain: keychainRecovery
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
            NavigationStack { SpiderLegalView(document: document).toolbar { ToolbarItem(placement: .confirmationAction) { Button(sidText("Готово", "Done", "Tayyor")) { legalDocument = nil }.accessibilityIdentifier("legal.done") } } }
        }
        .sheet(item: $authMethod) { method in
            SpyderBrowserAuthView(method: method, termsAccepted: termsAccepted) {
                authMethod = nil
                beginRecovery()
            }
        }
        .confirmationDialog(sidText("На устройстве есть сохранённый ID", "A saved ID exists on this device", "Qurilmada saqlangan ID mavjud"),
                            isPresented: $showExistingKeyWarning, titleVisibility: .visible) {
            Button(sidText("Восстановить существующий", "Restore existing ID", "Mavjud ID ni tiklash")) {
                beginRecovery()
            }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        } message: {
            Text(sidText("Восстанови сохранённый ID вместо создания нового. Мы не заменяем существующие ключи.", "Restore the saved ID instead of creating a new one. Existing keys are never replaced.", "Yangi ID yaratish o‘rniga saqlangan ID ni tiklang. Mavjud kalitlar almashtirilmaydi."))
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.27), value: step)
        .onChange(of: scenePhase) { _, phase in
            setupPhase = phase
            if phase == .active { continueSetup() }
            if phase == .background {
                cancelRecoveryCheck()
                identityJob?.cancel(); identityContext?.invalidate(); identityContext = nil; identityJob = nil; identityBusy = false
                reveal = false; focusedImport = nil; showCopyWarning = false; showImportedWords = false
                if step == .backup || step == .verify { answers = ["", "", ""]; step = .backup }
                if step == .importWallet { recovery.reset(count: recovery.count); importIssue = nil }

                if step == .start { showRecoveryOptions = false }
                authMethod = nil
                consentAction = nil
                if step == .consent { step = consentReturn }
                if step == .complete {
                    setupPlan = .resume; preparedBinding = nil; preparedEpoch = nil
                }
            }
        }
        .onAppear {
            setupPhase = scenePhase
            capturing = UIScreen.main.isCaptured
            if !isAddingAccount, access.finishingSetup, access.unlocked, step == .start {
                finishLocalSetup()
            }
        }
        .onDisappear {
            setupPhase = .inactive
            identityJob?.cancel(); identityContext?.invalidate(); cancelRecoveryCheck()
        }
        .alert(sidText("Безопасность Spyder ID", "Spyder ID security", "Spyder ID xavfsizligi"), isPresented: Binding(
            get: { access.errorMessage != nil },
            set: { if !$0 { access.errorMessage = nil } }
        )) {
            Button(sidText("Понятно", "OK", "Tushunarli"), role: .cancel) { access.errorMessage = nil }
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
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            capturing = UIScreen.main.isCaptured
            guard capturing, protectsWords else { return }
            if step == .importWallet { cancelRecoveryCheck() }
            reveal = false; showImportedWords = false; showCopyWarning = false; focusedImport = nil
            if step == .verify { answers = ["", "", ""]; step = .backup }
        }
        .accessibilityHidden(protectsWords && (scenePhase != .active || capturing))
        .allowsHitTesting(!(protectsWords && capturing))
        .overlay {
            if scenePhase != .active && (protectsWords || step == .keychain || step == .chooseName || step == .consent) {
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
            Spacer(minLength: 16)
            Image("SpyderLaunchLogo").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 64, height: 64).foregroundStyle(WalletTheme.contrast)
                .modifier(SpyderBrandHandoff(onAccent: true))
                .frame(width: 96, height: 96)
                .background(WalletTheme.accent, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .accessibilityHidden(true)
            Text(verbatim: "spyder.").font(.largeTitle.weight(.semibold))
            Text(sidText("Личные чаты без номера телефона", "Private chats without a phone number", "Telefon raqamisiz shaxsiy chatlar"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Выбери имя .spyder, чтобы друзья могли найти тебя. Это бесплатно.",
                         "Choose a free .spyder name so friends can find you.",
                         "Do‘stlaringiz sizni topishi uchun bepul .spyder nomini tanlang."))
                .foregroundStyle(WalletTheme.secondary)
            Spacer(minLength: 16)
            Button(sidText("Начать", "Get started", "Boshlash")) {
                guard step == .start, !access.hasWallet, scenePhase == .active else { return }
                entryIntent = .create
                guard canCreateNewID() else { showExistingKeyWarning = true; return }
                step = .chooseName
            }.buttonStyle(SpyderActionButtonStyle()).accessibilityIdentifier("entry.create")
            Button(sidText("У меня уже есть Spyder ID", "I already have a Spyder ID", "Menda Spyder ID bor")) {
                beginRecovery()
            }.buttonStyle(SpyderActionButtonStyle(.secondary)).accessibilityIdentifier("entry.existing")
            legalLinks
        }.foregroundStyle(WalletTheme.ink).frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private func canCreateNewID() -> Bool {
        access.refreshRecoveryOptions()
        do {
            guard access.recoverableWalletIDs.isEmpty, !SpiderGenesisPolicy.registrationPending(),
                  try SpyderPersonalBinding.read() == nil,
                  !SpyderIDRepository.hasVault(), !SpyderIDRepository.hasLegacyVault(),
                  SpyderRecoveryPreflight.canStartFresh() else { return false }
            return true
        } catch { return false }
    }

    private func beginRecovery() {
        guard !isAddingAccount, !access.hasWallet else { return }
        entryIntent = .existing
        setupPlan = .restore
        username = ""
        consentAction = nil
        access.refreshRecoveryOptions()
        step = .securityRecovery
    }

    private var recoveryChoices: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(sidText("Вернуться в Spyder", "Welcome back", "Spyder’ga qaytish"))
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Открой прежний ID с помощью ключа на этом устройстве или фразы восстановления.",
                         "Open your existing ID with a key saved on this device or your recovery phrase.",
                         "Avvalgi ID ni shu qurilmadagi kalit yoki tiklash iborasi bilan oching."))
                .foregroundStyle(WalletTheme.secondary)
            let hasKey = !access.recoverableWalletIDs.isEmpty
            if hasKey { storedKeyButton }
            if let saved = SpyderPersonalBinding.saved, access.recoverableWalletIDs.contains(saved.accountID) {
                Text(sidText("На устройстве уже есть ключ твоего ID. Вводить 24 слова не нужно.",
                             "Your ID key is already on this device. You don't need to enter 24 words.",
                             "ID kaliti bu qurilmada bor. 24 ta so‘zni kiritish shart emas."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            } else {
                Button { request(.recoveryWords) } label: {
                    Label(sidText("Восстановить по 24 словам", "Restore with 24 words", "24 so‘z bilan tiklash"), systemImage: "text.word.spacing")
                }.buttonStyle(SpyderActionButtonStyle(hasKey ? .secondary : .primary))
                    .accessibilityIdentifier("entry.recoverWords")
            }
            if !hasKey {
                Text(sidText("Сохранённый ключ пока не найден.", "No saved key found on this device.", "Bu qurilmada saqlangan kalit topilmadi."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                storedKeyButton
            }
            Label(sidText("Восстановление ID не возвращает историю сообщений автоматически. Никому не сообщай свои слова.",
                          "Restoring your ID doesn't automatically restore chats. Never share your words.",
                          "ID tiklanganda xabarlar tarixi avtomatik qaytmaydi. So‘zlarni hech kimga bermang."),
                  systemImage: "lock.shield").font(.subheadline).foregroundStyle(WalletTheme.secondary)
            if !SpyderUniversalAuthConfiguration.methods.isEmpty {
                DisclosureGroup(sidText("Отдельный веб-аккаунт", "Separate web account", "Alohida veb-akkaunt")) {
                    Text(sidText("Веб-вход не открывает чаты или сейф на iPhone.", "Web sign-in doesn't unlock chats or the vault on your iPhone.", "Veb-kirish iPhone’dagi chatlar yoki seyfni ochmaydi."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    ForEach(SpyderBrowserAuthMethod.allCases.filter { SpyderUniversalAuthConfiguration.methods.contains($0) }) { method in
                        Button(method.title) { request(.browser(method)) }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    }
                }
            }
        }.foregroundStyle(WalletTheme.ink)
    }

    private var storedKeyButton: some View {
        let found = !access.recoverableWalletIDs.isEmpty
        return Button { request(.storedKey) } label: {
            Label(found ? sidText("Использовать ключ устройства", "Use saved device key", "Qurilmadagi kalitdan foydalanish")
                        : sidText("Проверить связку ключей", "Check Keychain", "Keychain’ni tekshirish"), systemImage: "key.horizontal")
        }.buttonStyle(SpyderActionButtonStyle(found ? .primary : .secondary))
            .accessibilityIdentifier("entry.keychain")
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
    @ViewBuilder private var consentExplanation: some View {
        if case .localCreate? = consentAction {
            if case .register(let name) = setupPlan {
                Text(verbatim: name + ".spyder").font(.title2.weight(.semibold))
                    .foregroundStyle(WalletTheme.accentText)
                    .accessibilityIdentifier("entry.confirmedName")
                Text(sidText("После подтверждения имя, публичный ID и запись об устройстве попадут в открытый реестр тестовой сети. Исторические записи могут остаться навсегда.",
                             "Once confirmed, your name, public ID and device record will be added to the public test network registry. Historical records may remain permanently.",
                             "Tasdiqlangach, nomingiz, ochiq ID va qurilma yozuvi sinov tarmog‘ining ochiq reyestriga kiritiladi. Tarixiy yozuvlar doimiy qolishi mumkin."))
            } else {
                Text(sidText("Сейчас создадим ID только на устройстве. Чтобы открыть чаты, позднее заверши регистрацию в разделе Spyder ID в версии с поддержкой сети.",
                             "Your ID will stay on this device. To enable chats later, finish registration in Spyder ID using a network-enabled version.",
                             "ID hozircha faqat qurilmada saqlanadi. Chatlar uchun keyin tarmoqni qo‘llaydigan versiyada Spyder ID bo‘limida ro‘yxatdan o‘tishni yakunlang."))
            }
            Label(sidText("Для защиты ключа понадобится код-пароль устройства. После входа настрой восстановление на случай потери телефона.",
                          "You'll need a device passcode to protect your key. Set up recovery after signing in in case you lose your phone.",
                          "Kalitni himoyalash uchun qurilma kodi kerak. Telefon yo‘qolishi ehtimoli uchun kirgandan so‘ng tiklashni sozlang."),
                  systemImage: "lock.shield").font(.subheadline).foregroundStyle(WalletTheme.secondary)
        } else {
            Text(sidText("Ознакомься с условиями и политикой конфиденциальности перед входом в существующий аккаунт.",
                         "Review the terms and privacy policy before accessing your existing account.",
                         "Mavjud hisobga kirishdan avval shartlar va maxfiylik siyosati bilan tanishing."))
        }
    }

    private var consentPage: some View {
        let creating = consentAction == .localCreate
        return VStack(alignment: .leading, spacing: 18) {
            Text(creating ? sidText("Создать Spyder ID?", "Create Spyder ID?", "Spyder ID yaratilsinmi?")
                          : sidText("Перед входом", "Before signing in", "Kirishdan avval"))
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            consentExplanation
            legalLinks
            Button(creating ? sidText("Принять условия и создать ID", "Accept terms and create ID", "Shartlarni qabul qilib ID yaratish")
                            : sidText("Принять условия и продолжить", "Accept terms and continue", "Shartlarni qabul qilib davom etish")) {
                guard let action = consentAction, step == .consent, scenePhase == .active,
                      entryIntent.permits(action), !access.hasWallet else { return }
                acceptedTerms = SpiderGenesisPolicy.legalVersion
                consentAction = nil; step = consentReturn
                perform(action)
            }.buttonStyle(SpyderActionButtonStyle()).accessibilityIdentifier("entry.acceptTerms")
        }.foregroundStyle(WalletTheme.ink)
    }

    private func request(_ action: SpyderEntryAction) {
        guard !access.hasWallet, scenePhase == .active else { return }
        guard entryIntent.permits(action) else { return }
        if case .browser(let method) = action, !SpyderUniversalAuthConfiguration.methods.contains(method) { return }
        // A cached legal version alone never authorizes publishing a new name.
        if action == .localCreate || !termsAccepted {
            consentAction = action; consentReturn = step; step = .consent
        } else { perform(action) }
    }
    private func perform(_ action: SpyderEntryAction) {
        guard termsAccepted, !access.hasWallet, scenePhase == .active, entryIntent.permits(action) else { return }
        switch action {
        case .browser(let method):
            if SpyderUniversalAuthConfiguration.methods.contains(method) { authMethod = method }
        case .localCreate:
            guard canCreateNewID() else { showExistingKeyWarning = true; return }
            switch setupPlan {
            case .register, .local: create()
            case .restore, .resume: return
            }
        case .storedKey:
            setupPlan = .restore
            access.refreshRecoveryOptions(); step = .keychain
        case .recoveryWords:
            setupPlan = .restore
            recovery.reset(count: 24); step = .importWallet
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
            Button("Восстановить Spider ID · 24 слова") { recovery.reset(count: 24); step = .importWallet }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(!termsAccepted)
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
        let keys = access.recoverableWalletIDs
        let busy = access.recoveringStoredWallet || checkingRecovery
        return VStack(alignment: .leading, spacing: 16) {
            if keys.isEmpty {
                heading(sidText("Ключ не найден", "No saved key", "Kalit topilmadi"),
                        subtitle: sidText("На этом устройстве нет доступного ключа Spyder ID. Если у тебя есть 24 слова, восстанови доступ по ним.", "No Spyder ID key is available on this device. If you saved your 24 words, use them to restore access.", "Bu qurilmada Spyder ID kaliti topilmadi. 24 ta so‘zni saqlagan bo‘lsangiz, ular yordamida kirishni tiklang."))
                Button(sidText("Ввести 24 слова", "Enter 24 words", "24 ta so‘zni kiritish")) {
                    guard step == .keychain, scenePhase == .active, termsAccepted,
                          !access.recoveringStoredWallet, !checkingRecovery else { return }
                    if isAddingAccount {
                        recovery.reset(count: 24)
                        step = .importWallet
                    } else {
                        request(.recoveryWords)
                    }
                }.buttonStyle(SpyderActionButtonStyle()).disabled(busy)
                    .accessibilityIdentifier("entry.keychain.useWords")
            } else {
                heading(sidText("Вход через Keychain", "Sign in with Keychain", "Keychain orqali kirish"),
                        subtitle: sidText("Выбери сохранённый ID и подтверди доступ на устройстве. Вводить 24 слова не нужно.", "Choose a saved ID and confirm access on this device. You won’t need your 24 words.", "Saqlangan ID ni tanlab, qurilmada kirishni tasdiqlang. 24 ta so‘zni kiritish shart emas."))
            }
            ForEach(Array(keys.enumerated()), id: \.element) { index, id in
                Button {
                    guard step == .keychain, scenePhase == .active, termsAccepted, !busy else { return }
                    if isAddingAccount {
                        Task { @MainActor in
                            guard step == .keychain, setupPhase == .active else { return }
                            if await access.restoreStoredAccount(id), step == .keychain { finishLocalSetup() }
                        }
                    } else {
                        checkRecovery(account: id)
                    }
                } label: {
                    Label(id == WalletVault.legacyID
                          ? sidText("Основной Spyder ID", "Primary Spyder ID", "Asosiy Spyder ID")
                          : "Spyder ID \(index + 1) · \(id.prefix(6))",
                          systemImage: "key.horizontal")
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                }.buttonStyle(SpyderActionButtonStyle(keys.count == 1 ? .primary : .secondary))
                    .disabled(busy)
                    .accessibilityHint(sidText("Подтверди доступ на устройстве, чтобы восстановить ID.", "Confirm access on this device to restore your ID.", "ID ni tiklash uchun qurilmada kirishni tasdiqlang."))
                    .accessibilityIdentifier("entry.keychain.restore.\(index)")
            }
            if busy {
                ProgressView(sidText("Проверяем ключ…", "Checking key…", "Kalit tekshirilmoqda…"))
                    .frame(maxWidth: .infinity)
            }
            Button(sidText("Обновить список", "Refresh list", "Ro‘yxatni yangilash")) {
                guard scenePhase == .active, step == .keychain, !access.recoveringStoredWallet, !checkingRecovery else { return }
                access.refreshRecoveryOptions()
            }.buttonStyle(SpyderActionButtonStyle(.tertiary)).disabled(busy)
                .accessibilityIdentifier("entry.keychain.refresh")
        }.foregroundStyle(WalletTheme.ink)
            .privacySensitive().accessibilityHidden(scenePhase != .active)
            .allowsHitTesting(scenePhase == .active)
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
                if isAddingAccount {
                    if access.savePhrase(phrase) { finishLocalSetup() }
                } else if let publicID = try? PersonalIdentity.identityID(phrase) {
                    checkRecovery(importedID: publicID)
                } else {
                    importIssue = sidText("Не удалось проверить фразу. Проверь порядок слов.", "Couldn’t verify this phrase. Check the word order.", "Ibora tekshirilmadi. So‘zlar tartibini tekshiring.")
                }
            } label: { Text("Создать Spider ID") }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!isVerified)
        }.foregroundStyle(WalletTheme.ink).privacySensitive()
    }

    private var importFlow: some View {
        let valid = isValidImport
        let compact = collapsePastedWords && valid && !showImportedWords
        let filled = recovery.filled
        let progress = sidText("Заполнено \(filled) из \(recovery.count)", "\(filled) of \(recovery.count) entered", "\(recovery.count) tadan \(filled) ta kiritildi")
        return VStack(alignment: .leading, spacing: 16) {
            heading(sidText("Фраза восстановления", "Recovery phrase", "Tiklash iborasi"),
                    subtitle: sidText("Вставь фразу целиком или введи 24 английских слова по порядку.", "Paste the full phrase or enter all 24 English words in order.", "Iborani to‘liq joylashtiring yoki 24 ta inglizcha so‘zni tartib bilan kiriting."))
            Label(sidText("Используй только фразу Spyder ID. Не вводи слова от финансовых сервисов.", "Use only your Spyder ID phrase. Never enter a phrase from a financial service.", "Faqat Spyder ID iborasini ishlating. Moliyaviy xizmatlarning tiklash iborasini kiritmang."), systemImage: "lock.shield")
                .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Button {
                // Read the clipboard only following an explicit tap.
                guard step == .importWallet, scenePhase == .active, !UIScreen.main.isCaptured, !checkingRecovery else { return }
                if let text = UIPasteboard.general.string { pastePhrase(text) }
                else { importIssue = sidText("Нет текста для вставки. Введи слова вручную или попробуй снова.", "No text to paste. Enter the words or try pasting again.", "Joylashtirish uchun matn yo‘q. So‘zlarni kiriting yoki qayta urinib ko‘ring.") }
            } label: {
                Label(sidText("Вставить фразу", "Paste phrase", "Iborani joylashtirish"), systemImage: "doc.on.clipboard")
            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                .disabled(checkingRecovery).accessibilityIdentifier("entry.words.paste")
            if let importIssue {
                Label(importIssue, systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(WalletTheme.accentText)
                    .accessibilityIdentifier("entry.words.error")
            }
            ProgressView(value: Double(filled), total: Double(recovery.count)) {
                Text(progress).font(.subheadline.monospacedDigit()).foregroundStyle(WalletTheme.secondary)
            }.tint(WalletTheme.accent)
                .accessibilityLabel(sidText("Слова восстановления", "Recovery words", "Tiklash so‘zlari"))
                .accessibilityValue(progress)
            if showImportedWords {
                wordGrid(recovery.fields.map { $0.isEmpty ? "—" : $0 }).privacySensitive()
            } else if !compact {
                recoveryWordFields
            }
            if filled > 0 {
                Button {
                    guard step == .importWallet, scenePhase == .active, !UIScreen.main.isCaptured else { return }
                    focusedImport = nil
                    collapsePastedWords = false
                    showImportedWords.toggle()
                } label: {
                    Label(showImportedWords
                          ? sidText("Скрыть и исправить", "Hide and edit", "Yashirish va tahrirlash")
                          : sidText("Показать слова", "Show words", "So‘zlarni ko‘rsatish"),
                          systemImage: showImportedWords ? "eye.slash" : "eye")
                }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                    .accessibilityIdentifier("entry.words.visibility")
                if compact {
                    Button(sidText("Исправить слова", "Edit words", "So‘zlarni tahrirlash")) {
                        collapsePastedWords = false
                    }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                        .accessibilityIdentifier("entry.words.edit")
                }
            }
            if importIssue == nil, filled == recovery.count {
                Label(valid
                      ? sidText("Формат фразы верный", "Phrase format is valid", "Ibora formati to‘g‘ri")
                      : sidText("Проверь написание и порядок слов.", "Check the spelling and order of the words.", "So‘zlarning yozilishi va tartibini tekshiring."),
                      systemImage: valid ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(valid ? WalletTheme.ink : WalletTheme.accentText)
                    .accessibilityIdentifier("entry.words.validation")
            }
            Text(sidText("Фразы с дополнительным паролем BIP-39 не поддерживаются.", "Phrases with an additional BIP-39 passphrase are unsupported.", "Qo‘shimcha BIP-39 parolli iboralar qo‘llab-quvvatlanmaydi."))
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
            Button {
                guard step == .importWallet, termsAccepted, scenePhase == .active, !UIScreen.main.isCaptured, !checkingRecovery,
                      let phrase = importPhrase, isValidImport, !access.hasWallet || isAddingAccount else { return }
                focusedImport = nil
                showImportedWords = false
                guard isAddingAccount || canImportRoot(phrase) else { return }
                if isAddingAccount {
                    if access.savePhrase(phrase) { finishLocalSetup() }
                } else if let publicID = try? PersonalIdentity.identityID(phrase) {
                    checkRecovery(importedID: publicID)
                } else {
                    importIssue = sidText("Не удалось проверить фразу. Проверь порядок слов.", "Couldn’t verify this phrase. Check the word order.", "Ibora tekshirilmadi. So‘zlar tartibini tekshiring.")
                }
            } label: { Text(sidText("Восстановить ID", "Restore ID", "ID ni tiklash")) }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!valid || checkingRecovery || !termsAccepted || (access.hasWallet && !isAddingAccount))
                .accessibilityIdentifier("entry.words.restore")
            if checkingRecovery {
                ProgressView(sidText("Проверяем ID…", "Checking ID…", "ID tekshirilmoqda…"))
            }
            if filled > 0 || importIssue != nil {
                Button(sidText("Очистить поля", "Clear fields", "Maydonlarni tozalash")) {
                    focusedImport = nil
                    recovery.reset(count: recovery.count)
                    importIssue = nil
                    showImportedWords = false
                    collapsePastedWords = false
                }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                    .accessibilityIdentifier("entry.words.clear")
            }
        }.foregroundStyle(WalletTheme.ink).privacySensitive().disabled(checkingRecovery)
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { showImportedWords = false; focusedImport = nil }
                if phase == .background { collapsePastedWords = false }
            }
            .onChange(of: importIssue) { _, issue in
                if let issue, scenePhase == .active, !capturing {
                    UIAccessibility.post(notification: .announcement, argument: issue)
                }
            }
            .onDisappear { collapsePastedWords = false }
    }

    // A complete paste stays masked and the restore action stays in reach.
    // This flag is presentation only. Validation always uses the in-memory fields.
    @State private var collapsePastedWords = false

    private var recoveryWordFields: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 8) {
            ForEach(recovery.fields.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text("\(index + 1).").font(.footnote.monospacedDigit())
                        .foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
                    SecureField("", text: Binding(get: {
                        recovery.fields.indices.contains(index) ? recovery.fields[index] : ""
                    }, set: { value in updateWord(value, at: index) }))
                        .font(.body)
                        .textInputAutocapitalization(.never).autocorrectionDisabled(true)
                        .keyboardType(.asciiCapable).textContentType(nil)
                        .submitLabel(index == recovery.count - 1 ? .done : .next)
                        .focused($focusedImport, equals: index)
                        .onSubmit { advance(after: index) }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .accessibilityLabel(sidText("Слово \(index + 1) из 24", "Word \(index + 1) of 24", "24 ta so‘zdan \(index + 1)-so‘z"))
                        .accessibilityIdentifier("entry.words.field.\(index + 1)")
                        .privacySensitive()
                }.padding(.horizontal, 12).frame(minHeight: 52)
                    .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                    .onTapGesture { focusedImport = index }
            }
        }
    }

    private func cancelRecoveryCheck() {
        recoveryCheck?.cancel()
        recoveryCheck = nil
        recoveryContext?.invalidate()
        recoveryContext = nil
        access.cancelStoredRecovery()
    }

    // Keep only the public identifier across the await. A new edit, capture,
    // account switch or background transition invalidates the entire attempt.
    private func checkRecovery(account: String? = nil, importedID: String? = nil) {
        guard !checkingRecovery, !access.recoveringStoredWallet, setupPhase == .active,
              termsAccepted, !isAddingAccount, !access.hasWallet, entryIntent == .existing else { return }
        let origin = step
        let epoch = access.identitySessionEpoch
        let context = LAContext()
        recoveryContext = context
        recoveryCheck = Task { @MainActor in
            defer {
                context.invalidate()
                if recoveryContext === context { recoveryCheck = nil; recoveryContext = nil }
            }
            do {
                let binding = try SpyderPersonalBinding.read()
                if let id = account {
                    guard origin == .keychain, access.recoverableWalletIDs.contains(id),
                          SpyderSetupPlan.pendingMatches(id) else { throw SpyderIDFailure.identityMismatch }
                    if let binding, binding.accountID != id { throw SpyderIDFailure.identityMismatch }
                } else {
                    guard origin == .importWallet, !UIScreen.main.isCaptured, importedID != nil else { return }
                }
                try await SpyderRecoveryPreflight.verify(account: account, importedID: importedID,
                    binding: binding, context: context,
                    reason: sidText("Проверь ключ Spyder ID", "Verify your Spyder ID key", "Spyder ID kalitini tasdiqlang"))
                // The system sheet can return just before the active transition.
                // Do not trigger a second prompt while that sheet is dismissing.
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while setupPhase == .inactive, ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !Task.isCancelled, recoveryContext === context, origin == step,
                      !access.hasWallet, termsAccepted, entryIntent == .existing,
                      epoch == access.identitySessionEpoch else { return }
                guard setupPhase == .active else { throw SpyderIDFailure.locked }
                guard try SpyderPersonalBinding.read() == binding else { throw SpyderIDFailure.identityMismatch }
                if let id = account {
                    guard access.recoverableWalletIDs.contains(id), SpyderSetupPlan.pendingMatches(id) else {
                        throw SpyderIDFailure.identityMismatch
                    }
                    if await access.restoreStoredAccount(id), step == .keychain { finishLocalSetup() }
                } else {
                    guard !UIScreen.main.isCaptured, !capturing, let phrase = importPhrase, isValidImport,
                          try PersonalIdentity.identityID(phrase) == importedID, canImportRoot(phrase) else { return }
                    if access.savePhrase(phrase) { finishLocalSetup() }
                }
            } catch {
                guard !Task.isCancelled, recoveryContext === context, step == origin else { return }
                if case SpyderIDFailure.identityMismatch = error {
                    access.errorMessage = sidText("Этот ключ не совпадает с сохранённым ID. Проверь свой выбор. Данные не изменены.",
                                                  "This key doesn’t match the saved ID. Check your selection. No data was changed.",
                                                  "Kalit saqlangan ID ga mos emas. Tanlovni tekshiring. Ma’lumotlar o‘zgarmadi.")
                } else {
                    access.errorMessage = sidText("Проверка ID не завершена. Данные не изменены. Повтори проверку или выбери другой способ входа.",
                                                  "ID verification didn’t finish. Nothing changed. Retry or choose another way to sign in.",
                                                  "ID tekshiruvi tugamadi. Ma’lumotlar o‘zgarmadi. Qayta urining yoki boshqa usulni tanlang.")
                }
            }
        }
    }

    // savePhrase allocates a fresh account when the primary key already exists.
    // Do not activate an account that the persisted root would subsequently reject.
    private func canImportRoot(_ phrase: String) -> Bool {
        do {
            guard SpyderSetupPlan.pendingMatches(WalletVault.legacyID),
                  !(SpiderGenesisPolicy.registrationPending() && WalletVault.exists(id: WalletVault.legacyID)) else {
                throw SpyderIDFailure.identityMismatch
            }
            guard let binding = try SpyderPersonalBinding.read() else { return true }
            if WalletVault.exists(id: binding.accountID) {
                access.errorMessage = sidText("Ключ этого ID уже сохранён. Вернись и выбери восстановление из Keychain.", "This ID already has a key. Go back and restore it from Keychain.", "Bu ID kaliti saqlangan. Ortga qaytib, Keychain orqali tiklang.")
                return false
            }
            guard binding.accountID == WalletVault.legacyID,
                  try PersonalIdentity.identityID(phrase) == binding.identityID else { throw SpyderIDFailure.identityMismatch }
            return true
        } catch {
            access.errorMessage = sidText("Не удалось подтвердить ID. Ключи не изменены. Проверь, что все 24 слова относятся к этому ID.", "Couldn’t verify this ID. Your keys are unchanged. Check that all 24 words belong to this ID.", "ID ni tasdiqlab bo‘lmadi. Kalitlar o‘zgarmadi. 24 ta so‘z shu ID ga tegishli ekanini tekshiring.")
            return false
        }
    }

    private func pastePhrase(_ text: String) {
        guard step == .importWallet, scenePhase == .active, !UIScreen.main.isCaptured, !checkingRecovery else { return }
        guard RecoveryInputModel.tokens(text).count == 24, recovery.paste(text) else {
            importIssue = sidText("Фраза не вставлена. Нужны 24 английских слова без номеров.", "Nothing pasted. Use 24 English words without numbers.", "Ibora joylashtirilmadi. Raqamlarsiz 24 ta inglizcha so‘z kerak.")
            return
        }
        focusedImport = nil
        importIssue = nil
        showImportedWords = false
        collapsePastedWords = true
    }

    private func updateWord(_ value: String, at index: Int) {
        guard step == .importWallet, scenePhase == .active, !UIScreen.main.isCaptured,
              !showImportedWords, !checkingRecovery else { return }
        if RecoveryInputModel.tokens(value).count > 1 { pastePhrase(value); return }
        guard recovery.edit(value, at: index) else {
            importIssue = sidText("Слово \(index + 1) не изменено. Введи только английские буквы.", "Word \(index + 1) wasn’t changed. Use English letters only.", "\(index + 1)-so‘z o‘zgarmadi. Faqat inglizcha harflarni kiriting.")
            return
        }
        collapsePastedWords = false
        importIssue = nil
        if value.last?.isWhitespace == true && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { advance(after: index) }
    }

    private func advance(after index: Int) {
        guard step == .importWallet, scenePhase == .active, !UIScreen.main.isCaptured else { return }
        focusedImport = index + 1 < recovery.count ? index + 1 : nil
    }

    private func finishLocalSetup() {
        identityEligible = !isAddingAccount
        identityStatus = ""; preparedBinding = nil; preparedEpoch = nil
        phrase = ""; challenge = nil; answers = ["", "", ""]
        recovery.reset(); focusedImport = nil; showImportedWords = false
        step = .complete
        if identityEligible {
            do {
                try setupPlan.stageDraft(account: access.activeWalletID)
            } catch {
                // A pending or different local profile is never overwritten.
                setupPlan = .resume
                identityStatus = sidText("Черновик не сохранён. Подтверди вход, чтобы вернуться к существующему профилю без публикации.",
                                         "Draft not saved. Confirm access to return to the saved profile without publishing.",
                                         "Qoralama saqlanmadi. Hech narsani e’lon qilmasdan mavjud profilga qaytish uchun kirishni tasdiqlang.")
                return
            }
        }
        if identityEligible { connectIdentity() }
    }

    private var completion: some View {
        VStack(alignment: .leading, spacing: 20) {
            SpyderGenesisMark(progress: 1, total: 6)
            if isAddingAccount {
                Button(sidText("Готово", "Done", "Tayyor")) {
                    guard access.unlocked else { return }
                    access.finishSetup(); onComplete?()
                }.buttonStyle(SpyderActionButtonStyle())
            } else if !identityStatus.isEmpty {
                Text(sidText("Настройка приостановлена", "Setup paused", "Sozlash to‘xtatildi"))
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(identityStatus).foregroundStyle(WalletTheme.secondary).accessibilityIdentifier("entry.setupIssue")
                Button(sidText("Повторить", "Retry", "Qayta urinish")) {
                    identityStatus = ""
                    continueSetup()
                }.buttonStyle(SpyderActionButtonStyle()).disabled(identityBusy)
                    .accessibilityIdentifier("entry.retry")
                if let binding = currentPreparedBinding, canResumeLocally(binding) {
                    Button(sidText("Открыть локально без изменений", "Open locally without changes", "O‘zgartirmasdan mahalliy ochish")) {
                        setupPlan = .local(nil)
                        identityStatus = ""
                        continueSetup()
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                }
                Button(sidText("Заблокировать ID", "Lock ID", "ID ni qulflash")) {
                    access.lock()
                }.buttonStyle(SpyderActionButtonStyle(.tertiary))
            } else {
                Text(sidText("Защищаем твой ID", "Securing your ID", "ID himoyalanmoqda"))
                    .font(.title.bold()).accessibilityAddTraits(.isHeader)
                ProgressView(sidText("Подтверди доступ на устройстве", "Confirm access on this device", "Qurilmada kirishni tasdiqlang"))
                    .accessibilityIdentifier("entry.provisioning")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(WalletTheme.ink)
    }

    private var currentPreparedBinding: SpyderPersonalBinding? {
        guard let binding = preparedBinding, let epoch = preparedEpoch,
              access.hasWallet, access.finishingSetup, access.unlocked,
              access.identitySessionEpoch == epoch, access.identityBinding == binding,
              (try? SpyderPersonalBinding.read()) == binding,
              access.accounts.contains(where: { $0.id == binding.accountID }) else { return nil }
        return binding
    }

    private func canResumeLocally(_ binding: SpyderPersonalBinding) -> Bool {
        SpyderSetupPlan.pendingMatches(binding.accountID) &&
        UserDefaults.standard.object(forKey: WalletSessionPolicy.pendingSetupKey) as? String == binding.accountID &&
        access.accounts.map(\.id) == [binding.accountID] && access.activeWalletID == binding.accountID
    }

    /// A Face ID sheet may leave the app inactive when preparation returns.
    /// Wait for active without opening a second authentication prompt.
    private func continueSetup() {
        guard step == .complete, identityEligible, setupPhase == .active, !identityBusy,
              identityStatus.isEmpty, access.finishingSetup, access.unlocked else { return }
        guard let binding = currentPreparedBinding, let epoch = preparedEpoch else {
            connectIdentity()
            return
        }
        do {
            guard access.accounts.map(\.id) == [binding.accountID],
                  access.activeWalletID == binding.accountID else { throw SpyderIDFailure.identityMismatch }
            let ticket = SpyderIdentitySessionTicket(epoch: epoch, rootAccountID: binding.accountID,
                                                      identityID: binding.identityID)
            enrollment?.cancel()
            enrollment = try setupPlan.commit(ticket: ticket, linked: SpyderMessengerCutoverPolicy.nativeLinked)
            access.finishSetup()
            username = ""
            onComplete?()
        } catch {
            guard canResumeLocally(binding) else {
                identityStatus = sidText("Не удалось подтвердить, к какому ID относится настройка. Данные сохранены. Заблокируй ID и войди снова. Если ошибка повторится, обратись в поддержку.",
                                         "We couldn’t match setup to your ID. Your data is safe. Lock your ID and sign in again. Contact support if this continues.",
                                         "Sozlash qaysi ID ga tegishli ekanini tasdiqlab bo‘lmadi. Ma’lumotlar saqlandi. ID ni qulflab, qayta kiring. Takrorlansa, yordam xizmatiga murojaat qiling.")
                return
            }
            identityStatus = sidText("Не удалось сохранить настройки профиля. Ключ уже на устройстве. Повтори попытку или открой сохранённый профиль.",
                                     "Profile setup couldn't be saved. Your key is on this device. Retry or open your saved profile.",
                                     "Profil sozlamalari saqlanmadi. Kalit qurilmada. Qayta urinib ko‘ring yoki saqlangan profilni oching.")
        }
    }

    private func connectIdentity() {
        guard identityEligible, !identityBusy, access.unlocked, access.finishingSetup, setupPhase == .active else { return }
        let accounts = access.accounts.map(\.id)
        let context = LAContext()
        identityContext = context
        identityBusy = true; identityStatus = ""
        identityJob = Task { @MainActor in
            defer { context.invalidate() }
            do {
                let prepared = try await SpyderPersonalSetup.shared.prepare(accounts: accounts, context: context)
                guard !Task.isCancelled, identityContext === context else { return }
                guard access.unlocked, access.finishingSetup, setupPhase != .background,
                      access.accounts.map(\.id) == accounts else { throw SpyderIDFailure.identityMismatch }
                access.refreshIdentityBinding()
                guard access.identityBinding == prepared.binding, (try? SpyderPersonalBinding.read()) == prepared.binding else {
                    throw SpyderIDFailure.identityMismatch
                }
                preparedBinding = prepared.binding; preparedEpoch = access.identitySessionEpoch
                identityBusy = false; identityContext = nil; identityJob = nil
                continueSetup()
            } catch {
                guard !Task.isCancelled, identityContext === context else { return }
                identityBusy = false; identityContext = nil; identityJob = nil
                if let reason = (error as? LAError)?.code, [.userCancel, .systemCancel, .appCancel].contains(reason) {
                    identityStatus = sidText("Подтверждение отменено. Ключ сохранён на устройстве. Повтори, когда будешь готов.",
                                             "Confirmation cancelled. Your key is on this device. Retry when ready.",
                                             "Tasdiqlash bekor qilindi. Kalit qurilmada saqlandi. Tayyor bo‘lganda qayta urining.")
                } else {
                    identityStatus = error.localizedDescription
                }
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
            step = isAddingAccount ? .start : .securityRecovery
        case .keychain:
            cancelRecoveryCheck(); step = isAddingAccount ? .start : .securityRecovery
        case .chooseName, .securityRecovery: setupPlan = .resume; step = .start
        case .consent: consentAction = nil; step = consentReturn
        case .start, .complete: break
        }
    }
}

struct WalletUnlockView: View {
    @EnvironmentObject private var access: WalletAccess

    var body: some View {
        GeometryReader { viewport in
            ScrollView {
                VStack(spacing: 16) {
                    Spacer(minLength: 16)
                    Image("SpyderLaunchLogo")
                        .resizable().scaledToFit()
                        .frame(width: 80, height: 80)
                        .modifier(SpyderBrandHandoff())
                        .accessibilityHidden(true)
                    Text("Spyder ID")
                        .font(.title.bold()).foregroundStyle(WalletTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(sidText("Твой Spyder ID заблокирован", "Your Spyder ID is locked", "Spyder ID qulflangan"))
                        .font(.body).foregroundStyle(WalletTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 16)
                    Button { access.unlock() } label: {
                        Label("Разблокировать", systemImage: "lock.open")
                    }
                    .buttonStyle(SpyderActionButtonStyle())
                    .accessibilityIdentifier("launch.unlock")
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 540, minHeight: max(0, viewport.size.height - 48))
                .padding(.horizontal, WalletTheme.pageInset).padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(WalletTheme.canvas.ignoresSafeArea())
        .alert(sidText("Не удалось разблокировать", "Couldn’t unlock", "Qulfni ochib bo‘lmadi"), isPresented: Binding(
            get: { access.errorMessage != nil },
            set: { if !$0 { access.errorMessage = nil } }
        )) {
            Button(sidText("Понятно", "OK", "Tushunarli"), role: .cancel) { access.errorMessage = nil }
        } message: { Text(access.errorMessage ?? "") }
    }
}
