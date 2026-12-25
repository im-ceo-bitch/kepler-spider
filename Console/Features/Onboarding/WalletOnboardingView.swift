import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SpyderCore
import LocalAuthentication

private enum SetupStep { case start, backup, verify, importWallet, keychain, qr, complete }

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
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.termsKey) private var acceptedTerms = ""
    @State private var legalDocument: SpiderLegalDocument?
#if SPYDER_MESSENGER_V2
    @State private var authMethod: SpyderBrowserAuthMethod?
#endif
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
    private var isValidImport: Bool {
        guard let phrase = recovery.completePhrase else { return false }
        return recovery.count == 24 && (try? WalletVault.canonicalPhrase(phrase)) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if step != .start && step != .complete && !cloudBusy {
                    SpyderNavigationButton(symbol: "chevron.left", label: "Назад") { goBack() }
                } else if step == .start && isAddingAccount {
                    SpyderNavigationButton(symbol: "xmark", label: "Закрыть") { dismiss() }
                }
                Text(verbatim: isAddingAccount ? "Spider Messenger" : "Spyder ID")
                    .font(.headline)
                Spacer()
                switch step {
                case .backup: stepLabel("01 / 02")
                case .verify: stepLabel("02 / 02")
                default: EmptyView()
                }
                if step == .start { SpiderLanguageMenu(language: $language) }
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
#if SPYDER_MESSENGER_V2
                            if isAddingAccount { welcome } else { universalWelcome }
#else
                            welcome
#endif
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
#if SPYDER_MESSENGER_V2
        .sheet(item: $authMethod) { method in
            SpyderBrowserAuthView(method: method, termsAccepted: termsAccepted) {
                authMethod = nil
                identityImport = true; recovery.reset(count: 24); step = .importWallet
            }
        }
#endif
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.27), value: step)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                access.cancelStoredRecovery()
                identityJob?.cancel(); identityContext?.invalidate(); identityJob = nil; identityBusy = false
                reveal = false; focusedImport = nil; showCopyWarning = false; showImportedWords = false
                if step == .backup || step == .verify { answers = ["", "", ""]; step = .backup }
                if step == .importWallet { recovery.reset(count: recovery.count); importIssue = nil; testPhraseOnly = false }
                if step == .keychain { testPhraseOnly = false }
                if step == .start {
                    showRecoveryOptions = false
#if SPYDER_MESSENGER_V2
                    authMethod = nil
#endif
                }
                if cloudBusy { cloudAttempt = UUID(); cloudBusy = false }
            }
        }
        .onAppear {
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
        .overlay {
            if scenePhase != .active && (step == .backup || step == .verify || step == .importWallet || step == .keychain || step == .qr) {
                WalletTheme.canvas.ignoresSafeArea()
            }
        }
    }

    private var termsAccepted: Bool { isAddingAccount || acceptedTerms == SpiderGenesisPolicy.legalVersion }

#if SPYDER_MESSENGER_V2
    private var universalWelcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                Image("SpyderLaunchLogo").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 54, height: 54).foregroundStyle(WalletTheme.contrast)
                    .frame(width: 84, height: 84)
                    .background(WalletTheme.accent, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .accessibilityHidden(true)
                Text(sidText("Твоя цифровая личность", "Your digital identity"))
                    .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(sidText("Собственный ID, защищённая связь и локальное хранилище. Начни без отдельного пароля и обязательной записи 24 слов.", "Your own ID, secure communication and local vault. Get started without a separate password or mandatory recovery phrase backup."))
                    .font(.body).foregroundStyle(WalletTheme.secondary)
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "key.horizontal").font(.title2).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(sidText("Приватный ID — бесплатно", "Your private ID — free")).font(.headline)
                        Text(sidText("Приватные ключи создаются на устройстве. Регистрация в проверяемой сети — следующий этап.", "Private keys are created on your device. Registration on the verifiable network is the next step."))
                            .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
            }
            Button {
                acceptedTerms = termsAccepted ? "" : SpiderGenesisPolicy.legalVersion
            } label: {
                Label(sidText("Принимаю условия использования и ознакомлен с политикой конфиденциальности", "I accept the Terms of Use and acknowledge the Privacy Policy"),
                      systemImage: termsAccepted ? "checkmark.square.fill" : "square")
                    .font(.subheadline).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(termsAccepted ? .isSelected : [])
            HStack {
                Button(sidText("Условия", "Terms")) { legalDocument = .terms }.frame(minHeight: 44)
                Spacer()
                Button(sidText("Конфиденциальность", "Privacy")) { legalDocument = .privacy }.frame(minHeight: 44)
            }.font(.subheadline)
            Button(sidText("Создать Spyder ID", "Create Spyder ID")) { create() }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!termsAccepted)
            if !termsAccepted {
                Text(sidText("Прими условия, чтобы начать.", "Accept the terms to get started.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            VStack(spacing: 10) {
                ForEach([SpyderBrowserAuthMethod.apple, .google, .email], id: \.self) { method in
                    Button {
                        authMethod = method
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: method.symbol).font(.title3).frame(width: 26)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(method.title).font(.headline)
                                if !SpyderUniversalAuthConfiguration.methods.contains(method) {
                                    Text(sidText("Пока недоступно", "Not available yet")).font(.caption).foregroundStyle(WalletTheme.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(WalletTheme.secondary)
                        }.padding(.vertical, 12).padding(.horizontal, 16)
                            .frame(minHeight: 56).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .disabled(!termsAccepted)
                }
                DisclosureGroup(isExpanded: $showRecoveryOptions) {
                    VStack(spacing: 10) {
                        Button {
                            authMethod = .passkey
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(SpyderBrowserAuthMethod.passkey.title, systemImage: "person.badge.key")
                                if !SpyderUniversalAuthConfiguration.methods.contains(.passkey) {
                                    Text(sidText("Пока недоступно", "Not available yet")).font(.caption)
                                }
                            }
                        }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        Button(sidText("Восстановить по 24 словам", "Restore with 24 words")) {
                            identityImport = true; recovery.reset(count: 24); step = .importWallet
                        }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        Button(sidText("Восстановить из Keychain", "Restore from Keychain")) {
                            access.refreshRecoveryOptions(); step = .keychain
                        }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    }.padding(.top, 10)
                } label: {
                    Label(sidText("Продолжить со Spyder ID", "Continue with Spyder ID"), systemImage: "person.crop.circle")
                        .font(.headline).frame(minHeight: 48)
                }.tint(WalletTheme.ink).padding(12)
                    .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
                    .disabled(!termsAccepted)
            }
            Label(sidText("Настроить восстановление можно позже. Без резервного способа потеря телефона может означать потерю ID.", "Set up recovery later. Without a recovery method, losing your phone may mean losing your ID."), systemImage: "lock")
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.foregroundStyle(WalletTheme.ink).frame(maxWidth: .infinity, alignment: .leading)
    }
#endif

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
                if let text = UIPasteboard.general.string { pastePhrase(text) }
            } label: { Label("Вставить из буфера обмена", systemImage: "doc.on.clipboard") }
                .buttonStyle(SpyderActionButtonStyle(.secondary))
            if showImportedWords {
                wordGrid(recovery.fields.map { $0.isEmpty ? "—" : $0 }).privacySensitive()
            } else {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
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
                guard let phrase = recovery.completePhrase, isValidImport else { return }
                focusedImport = nil
                if access.savePhrase(phrase) { finishLocalSetup() }
            } label: { Text("Восстановить") }
                .buttonStyle(SpyderActionButtonStyle()).disabled(!isValidImport || cloudBusy)
        }.foregroundStyle(WalletTheme.ink).privacySensitive()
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
        identityStatus = ""; identityConnected = false
        phrase = ""; challenge = nil; answers = ["", "", ""]
        recovery.reset(); focusedImport = nil; showImportedWords = false; walletName = access.activeAccountName
        step = .complete
        if identityEligible { connectIdentity() }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private var completion: some View {
        VStack(alignment: .center, spacing: 20) {
            Image(systemName: "checkmark").font(.largeTitle.weight(.semibold))
                .foregroundStyle(WalletTheme.contrast).frame(width: 84, height: 84)
                .background(WalletTheme.accent, in: Circle())
            Text(identityConnected ? sidText("Локальный ID готов", "Local ID is ready") : sidText("Настройка Spyder ID", "Setting up Spyder ID")).font(.largeTitle.weight(.semibold)).foregroundStyle(WalletTheme.ink)
            Text(sidText("Далее ты сможешь зарегистрировать свой ID в тестовой сети Spyder и выбрать имя .spyder.", "Next you can register your ID on the Spyder test network and choose a .spyder name.")).foregroundStyle(WalletTheme.secondary)
            if !isAddingAccount {
                WalletCard {
                    Toggle(isOn: Binding(get: { access.appLockEnabled }, set: { access.setAppLockEnabled($0) })) {
                        Label("Блокировка приложения", systemImage: "faceid").font(.headline)
                    }.tint(WalletTheme.accent)
                }
                Text("Необязательно. Настройку можно изменить позже. Секретные ключи остаются защищены.")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            if identityEligible {
                WalletCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Spyder ID").font(.headline)
                        Text(LocalizedStringKey(identityConnected ? "Spyder ID и личное хранилище Spider Pass настроены на этом устройстве." : "Подтверди локальную настройку кодом устройства или Face ID.")).font(.footnote)
                        Label("Регистрация в сети не подтверждена", systemImage: "clock")
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                        if identityBusy { ProgressView() }
                        else if !identityConnected {
                            Button("Повторить настройку") { connectIdentity() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        }
                        if !identityStatus.isEmpty { Text(identityStatus).font(.footnote) }
                    }
                }
            }
            Button(sidText("Продолжить настройку Spider ID", "Continue Spider ID setup")) {
                guard access.unlocked, identityConnected else { return }
#if SPYDER_MESSENGER_V2
                if !isAddingAccount, let binding = access.identityBinding {
                    UserDefaults.standard.removeObject(forKey: SpiderGenesisPolicy.deferredKey)
                    UserDefaults.standard.set(binding.accountID, forKey: SpiderGenesisPolicy.pendingKey)
                }
#endif
                access.finishSetup(); onComplete?()
            }.buttonStyle(SpyderActionButtonStyle()).disabled(identityBusy || !identityConnected || !access.unlocked)
        }.frame(maxWidth: .infinity).padding(.vertical, 24).foregroundStyle(WalletTheme.ink)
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
                _ = try await SpyderPersonalSetup.shared.prepare(accounts: accounts, context: context)
                guard !Task.isCancelled, access.unlocked, access.accounts.map(\.id) == accounts else { return }
                access.refreshIdentityBinding()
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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 9) {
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
            step = .start
        case .keychain, .qr:
            access.cancelStoredRecovery(); testPhraseOnly = false; step = .start
        case .start, .complete: break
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
            Text("Spider Messenger")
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
