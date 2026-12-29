#if SPYDER_MESSENGER_V2
import SwiftUI
import LocalAuthentication
import Security
import SpyderCore
import UIKit

/// The profile has already been saved by onboarding. Only a fresh, exact,
/// single-use request can initiate a registration on appearance.
@MainActor struct SpiderGenesisView: View {
    @EnvironmentObject private var access: WalletAccess
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var deferredAccount = ""
    let ticket: SpyderIdentitySessionTicket
    let enrollment: SpyderEnrollmentRequest?

    @State private var next = SpyderEnrollmentStep.inspect
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var baseline = SpiderGenesisPolicy.Profile()
    @State private var loaded = false
    @State private var profileIssue: String?
    @State private var busy = false
    @State private var completed = 1
    @State private var verifiedName: String?
    private struct NameCheck: Equatable { let name: String; let device: String; let run: UUID }
    @State private var check: NameCheck?
    @State private var availableNames: [String] = []
    @State private var unavailableName: String?
    @State private var notice = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var auth: LAContext?
    @State private var signingApproval: LAContext?
    // Environment values captured by a long-running task can be out of date
    // when a system authentication dialog closes.
    @State private var foreground: ScenePhase = .inactive
    @State private var showRecovery = false
    @State private var started = false
    @State private var needsResumeCheck = false
    @State private var handedOff = false
    @FocusState private var editingName: Bool

    private var label: String? { try? IdentityNetworkOperation.label(profile.domain) }
    private var validName: Bool { label != nil && label != unavailableName }
    private var stages: [String] {
        [
            sidText("Локальный ID", "Local ID", "Mahalliy ID"),
            sidText("Регистрация ID", "ID registration", "ID ni ro‘yxatdan o‘tkazish"),
            sidText("Доверенное устройство", "Trusted device", "Ishonchli qurilma"),
            sidText("Имя .spyder", ".spyder name", ".spyder nomi"),
            sidText("Защищённая связь", "Secure connection", "Himoyalangan aloqa"),
            sidText("Доступ к чатам", "Chat access", "Chatlarga kirish")
        ]
    }
    private var heading: String {
        if completed == 6 { return sidText("Чаты готовы", "Chats are ready", "Chatlar tayyor") }
        if busy {
            if completed >= 4 { return sidText("Подключаем чаты", "Connecting chats", "Chatlar ulanmoqda") }
            if next == .inspect { return sidText("Проверяем Spyder ID", "Checking Spyder ID", "Spyder ID tekshirilmoqda") }
            if next == .name { return sidText("Подтверждаем имя", "Confirming your name", "Nom tasdiqlanmoqda") }
            if next == .device { return sidText("Подключаем устройство", "Connecting this device", "Qurilma ulanmoqda") }
            return sidText("Создаём Spyder ID", "Creating Spyder ID", "Spyder ID yaratilmoqda")
        }
        if next.needsName { return sidText("Имя для чатов", "Your chat name", "Chatdagi nomingiz") }
        if next == .device { return sidText("Новое устройство", "New device", "Yangi qurilma") }
        return sidText("Подключение чатов", "Chat setup", "Chatlarni sozlash")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                SpyderGenesisMark(progress: completed, total: stages.count)
                Text(heading).font(.largeTitle.bold()).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let verifiedName {
                    Label(verifiedName, systemImage: "at").font(.headline).textSelection(.enabled)
                } else if busy, next.needsName, let label {
                    Text(verbatim: label + ".spyder").font(.headline)
                }
                if busy {
                    ProgressView().accessibilityLabel(heading)
                } else if loaded && next.needsName {
                    nameEditor
                }
                if let profileIssue {
                    Label(profileIssue, systemImage: "exclamationmark.circle")
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        .accessibilityIdentifier("genesis.profileIssue")
                }
                if !notice.isEmpty {
                    Text(notice).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                        .multilineTextAlignment(.center).accessibilityAddTraits(.updatesFrequently)
                        .accessibilityIdentifier("genesis.status")
                }
                if completed != 6 { actions }
                details
            }
            .padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }
        .background(WalletTheme.canvas.ignoresSafeArea()).foregroundStyle(WalletTheme.ink)
        .privacySensitive().modifier(SIDPrivacyShield())
        .accessibilityHidden(phase != .active)
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showRecovery) { NavigationStack { SpiderRecoveryPhraseView() } }
        .onAppear { foreground = phase; beginIfActive() }
        .onDisappear {
            foreground = .background
            if enrollment?.ticket == ticket { enrollment?.cancel() }
            cancel()
            if !handedOff, pendingAccount == ticket.rootAccountID { chat.endCandidateSession(ticket: ticket) }
        }
        .onChange(of: phase) { _, value in
            foreground = value
            if value == .inactive || value == .background { saveDraftIfNeeded() }
            if value == .background {
                needsResumeCheck = true; reset()
            } else if value == .active { beginIfActive() }
        }
        .onChange(of: access.unlocked) { _, value in if !value { reset() } }
        .onChange(of: chat.candidateReady) { _, ready in
            if !ready, !handedOff, completed == 6, pendingAccount == ticket.rootAccountID { reset() }
        }
        // Use the current scene phase after any system authentication sheet.
        .onChange(of: completed) { _, value in if value == 6 { handOffIfReady() } }
    }

    private var nameEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(sidText("Имя пользователя", "Username", "Foydalanuvchi nomi"), text: $profile.domain)
                    .accessibilityIdentifier("genesis.name")
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).focused($editingName)
                    .submitLabel(.done).onSubmit { editingName = false }
                    .onChange(of: profile.domain) { _, _ in
                        notice = ""
                        if label != unavailableName { unavailableName = nil; check = nil; availableNames = [] }
                    }
                if !profile.domain.lowercased().hasSuffix(".spyder") {
                    Text(verbatim: ".spyder").foregroundStyle(WalletTheme.secondary)
                }
            }
            .padding(14).frame(minHeight: 52)
            .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if let label, label == unavailableName {
                Label(sidText("Это имя занято. Выбери другое.", "This name is taken. Choose another.", "Bu nom band. Boshqasini tanlang."), systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(WalletTheme.accentText)
                if let check, check.name == label, phase == .active {
                    alternatives(check)
                }
            } else if let label {
                Text(sidText("Имя \(label).spyder будет публичным.", "\(label).spyder will be public.", "\(label).spyder hammaga ko‘rinadi."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            } else {
                Text(sidText("Укажи свободное публичное имя. От 3 до 32 латинских букв или цифр. Дефис можно поставить внутри.", "Choose a public name with 3–32 Latin letters or digits. Hyphens are allowed inside.", "Ochiq nom uchun 3–32 ta lotin harfi yoki raqam kiriting. O‘rtada chiziqcha qo‘yish mumkin."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            if next == .register {
                Text(sidText("Подтверди регистрацию ID, устройства и имени в тестовой сети Spyder. Это бесплатно.", "Confirm your ID, device and name on the Spyder test network. Registration is free.", "Spyder sinov tarmog‘ida ID, qurilma va nomni tasdiqlang. Ro‘yxatdan o‘tish bepul."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
        }
    }

    /// Read-only lookups can run while the person edits. A suggestion is
    /// never a reservation, permission to publish, or an automatic retry.
    private func alternatives(_ request: NameCheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(availableNames, id: \.self) { name in
                Button {
                    guard foreground == .active, isCurrent, !busy, check == request, label == request.name else { return }
                    profile.domain = name
                    editingName = false
                } label: {
                    Text(verbatim: name + ".spyder").frame(minHeight: 44, alignment: .leading)
                }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    .accessibilityIdentifier("genesis.alternative." + name)
            }
            if !availableNames.isEmpty {
                Text(sidText("Эти имена были свободны при проверке. Подтверди выбранное имя.",
                             "Available at the last check. Confirm the name you choose.",
                             "Tekshiruv paytida bu nomlar bo‘sh edi. Tanlangan nomni tasdiqlang."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
        }
        .task(id: request) { await findAlternatives(request) }
    }

    private func findAlternatives(_ request: NameCheck) async {
        let current = {
            !Task.isCancelled && foreground == .active && isCurrent && !busy &&
            generation == request.run && check == request && label == request.name
        }
        guard current(), let network = try? SpyderAccountNetwork() else { return }
        for name in SpyderNameAlternatives.candidates(for: request.name) {
            guard current(), availableNames.count < 2 else { return }
            guard let result = try? await network.status(identity: ticket.identityID, device: request.device,
                controller: nil, name: name, stillCurrent: current), current(),
                  result.stage == "device_active", result.active_name == nil else { return }
            if result.name_available == true, !availableNames.contains(name) { availableNames.append(name) }
        }
    }

    private func nameConflict(_ name: String, device: String) {
        availableNames = []
        check = NameCheck(name: name, device: device, run: generation)
        unavailableName = name
        notice = ""
    }

    @ViewBuilder private var actions: some View {
        if busy {
            Button(sidText("Приостановить", "Pause", "To‘xtatib turish")) { reset() }
                .buttonStyle(SpyderActionButtonStyle(.secondary))
                .accessibilityIdentifier("genesis.pause")
        } else {
            VStack(spacing: 12) {
                if !loaded {
                    Button(sidText("Повторить проверку", "Retry verification", "Qayta tekshirish")) {
                        load()
                        run(write: false)
                    }.buttonStyle(SpyderActionButtonStyle(next == .activate ? .secondary : .primary))
                        .accessibilityIdentifier("genesis.retryProfile")
                }
                if loaded || next == .activate {
                    Button(next.primaryTitle) {
                        editingName = false
                        switch next {
                        case .inspect, .blocked: load(); run(write: false)
                        case .activate: run(write: false, activateExisting: true)
                        case .register, .name, .device: run(write: true)
                        }
                    }.buttonStyle(SpyderActionButtonStyle())
                        .disabled(next.needsName && !validName)
                        .accessibilityIdentifier("genesis.primary")
                }
                Button(sidText("Продолжить локально", "Continue locally", "Mahalliy rejimda davom etish")) { continueLocally() }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
                    .accessibilityIdentifier("genesis.local")
                Text(sidText("Локально можно пользоваться профилем и Spyder Pass. Чаты подключишь позже.", "Use your profile and Spyder Pass locally. You can connect chats later.", "Profil va Spyder Pass qurilmada ishlaydi. Chatlarni keyin ulashingiz mumkin."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private var details: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(stages.indices, id: \.self) { index in
                    let done = index < completed
                    HStack {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? WalletTheme.ink : WalletTheme.secondary)
                        Text(stages[index])
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(stages[index])
                    .accessibilityValue(done ? sidText("Подтверждено", "Confirmed", "Tasdiqlandi") : sidText("Ожидает", "Pending", "Kutilmoqda"))
                }
                Text(sidText("В тестовой сети Spyder регистрация бесплатна. iPhone может несколько раз запросить подтверждение для защиты ID.", "Registration on the Spyder test network is free. Your iPhone may ask for confirmation several times to protect your ID.", "Spyder sinov tarmog‘ida ro‘yxatdan o‘tish bepul. ID ni himoyalash uchun iPhone bir necha marta tasdiq so‘rashi mumkin."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                if !busy {
                    Button(sidText("Настроить восстановление", "Set up recovery", "Tiklashni sozlash")) { showRecovery = true }
                        .buttonStyle(SpyderActionButtonStyle(.tertiary))
                    if loaded && next == .name && validName {
                        Button(sidText("Проверить доступность имени", "Check name availability", "Nom bo‘shligini tekshirish")) {
                            run(write: false, checkName: true)
                        }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                    }
                }
            }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(sidText("Этапы подключения", "Setup details", "Ulanish bosqichlari"))
                .font(.headline).frame(minHeight: 44)
        }
        .accessibilityIdentifier("genesis.details")
    }

    private var isCurrent: Bool {
        !handedOff && pendingAccount == ticket.rootAccountID && deferredAccount != ticket.rootAccountID &&
        access.isCurrentIdentity(ticket, active: foreground != .background)
    }

    private func beginIfActive() {
        guard foreground == .active, isCurrent else { return }
        if completed == 6 { handOffIfReady(); return }
        guard !busy, !started || needsResumeCheck else { return }
        let fresh = !started && !needsResumeCheck
        started = true; needsResumeCheck = false
        load()
        if fresh, let enrollment, enrollment.ticket == ticket {
            if let name = enrollment.name {
                guard loaded, label == name, enrollment.consume(for: ticket, name: name) else {
                    enrollment.cancel()
                    run(write: false); return
                }
                next = .register
                run(write: true)
                return
            }
            // A restored ID may have an old draft on disk. Never include that
            // draft in an automatic request or use it to approve a new name.
            if enrollment.consume(for: ticket, name: nil) {
                run(write: false, activateExisting: true)
                return
            }
        }
        run(write: false)
    }

    private func handOffIfReady() {
        guard !handedOff, foreground == .active, phase == .active, completed == 6 else { return }
        guard access.isCurrentIdentity(ticket, active: phase != .background),
              pendingAccount == ticket.rootAccountID, deferredAccount != ticket.rootAccountID,
              let verifiedName, chat.isCandidateReady(for: ticket),
              chat.activePersonaID == ticket.identityID, chat.myUsername == verifiedName else {
            reset(); return
        }
        // Keep the verified runtime lease alive as the root takes over.
        handedOff = true; deferredAccount = ""; pendingAccount = ""
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func load() {
        guard !loaded, isCurrent else { return }
        do {
            profile = try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID)
            baseline = profile; loaded = true; profileIssue = nil
        } catch {
            profileIssue = sidText("Не удалось прочитать профиль. Данные не изменены. Можно проверить имеющийся ID. Для регистрации повтори загрузку профиля.", "Could not read the profile. Your data is unchanged. You can check an existing ID. Reload the profile to register.", "Profil o‘qilmadi. Ma’lumotlar o‘zgarmadi. Mavjud ID ni tekshirish mumkin. Ro‘yxatdan o‘tish uchun profilni qayta yuklang.")
        }
    }

    private func saveDraftIfNeeded() {
        guard loaded, !busy, !handedOff, profile != baseline, validName, let label,
              pendingAccount == ticket.rootAccountID, deferredAccount != ticket.rootAccountID,
              access.isCurrentIdentity(ticket, active: true) else { return }
        do { profile.domain = label; try saveProfile() }
        catch { handleConflict() }
    }

    private func saveProfile() throws {
        guard loaded else { throw SpyderIdentityProfilePolicy.Failure.corrupt }
        guard profile != baseline else { return }
        baseline = try SpyderIdentityProfilePolicy.saveGenesis(account: ticket.rootAccountID, expected: baseline, draft: profile)
    }

    private func continueLocally() {
        guard !busy, phase == .active, isCurrent else { return }
        // Never strand someone offline because of a malformed draft. Only a
        // valid edit can update the previous value, and no name is published.
        if loaded, validName, let label {
            do { profile.domain = label; try saveProfile() }
            catch { handleConflict(); return }
        }
        cancel()
        chat.endCandidateSession(ticket: ticket)
        deferredAccount = ticket.rootAccountID // Keep pendingAccount intact.
    }

    private func handleConflict() {
        loaded = false; next = .inspect
        profileIssue = sidText("Профиль изменился или не сохранился. Проверь его ещё раз. Прежние данные не заменены.", "The profile changed or could not be saved. Check it again. Existing data was preserved.", "Profil o‘zgardi yoki saqlanmadi. Uni qayta tekshiring. Avvalgi ma’lumotlar saqlandi.")
    }

    private func cancel() {
        generation = UUID()
        job?.cancel(); job = nil; auth?.invalidate(); auth = nil; busy = false
        signingApproval?.invalidate(); signingApproval = nil
    }
    private func reset() {
        guard !handedOff else { return }
        cancel(); chat.endCandidateSession(ticket: ticket)
        completed = 1; verifiedName = nil; next = .inspect
        check = nil; unavailableName = nil; availableNames = []
        notice = sidText("Подключение приостановлено. Твой ID сохранён. Проверь статус, чтобы продолжить.", "Setup paused. Your ID is saved. Check the status to continue.", "Ulanish to‘xtatildi. ID saqlangan. Davom etish uchun holatni tekshiring.")
    }

    private func reportFailure(_ error: Error) {
        let cancelled = sidText("Подтверждение отменено. ID сохранён. Попробуй снова, когда будешь готов.", "Confirmation cancelled. Your ID is saved. Try again when ready.", "Tasdiqlash bekor qilindi. ID saqlangan. Tayyor bo‘lganingizda qayta urinib ko‘ring.")
        let denied = sidText("Не удалось подтвердить доступ. Разблокируй устройство и повтори. ID сохранён.", "Could not verify access. Unlock your device and try again. Your ID is saved.", "Kirish tasdiqlanmadi. Qurilmani qulfdan chiqarib qayta urinib ko‘ring. ID saqlangan.")
        if let authError = error as? LAError {
            switch authError.code {
            case .userCancel, .systemCancel, .appCancel: notice = cancelled
            default: notice = denied
            }
            return
        }
        if let identity = error as? PersonalIdentityError, case .keychain(let code) = identity {
            notice = code == errSecUserCanceled ? cancelled : denied
            return
        }
        if let vault = error as? WalletVault.VaultError, case .failed(let code) = vault {
            notice = code == errSecUserCanceled ? cancelled : denied
            return
        }
        if let network = error as? SpyderAccountNetwork.Failure, case .pending = network {
            notice = sidText("Синхронизация ещё идёт. ID сохранён. Проверь статус позже.", "Sync is incomplete. Your ID is saved. Check again later.", "Sinxronlash tugamadi. ID saqlangan. Holatni keyinroq tekshiring.")
            return
        }
        notice = sidText("Не удалось подключить чаты. Твой ID сохранён. Проверь интернет и попробуй снова.", "Could not connect chats. Your ID is saved. Check your connection and try again.", "Chatlar ulanmadi. ID saqlangan. Internetni tekshirib qayta urinib ko‘ring.")
    }

    // Authentication can finish just before iOS reactivates our scene. Wait
    // briefly for that event. A background transition cancels the operation.
    private func requireForeground(_ token: UUID) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while foreground == .inactive && ContinuousClock.now < deadline {
            guard generation == token, isCurrent else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard generation == token, foreground == .active, isCurrent else { throw CancellationError() }
    }

    // Only public identifiers and the completed envelope leave this worker.
    // Its owning run invalidates the outstanding LA contexts when cancelled.
    private nonisolated static func protectedWork<Result: Sendable>(
        _ body: @escaping @Sendable () async throws -> Result
    ) async throws -> Result {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let result = try await body()
            try Task.checkCancellation()
            return result
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    private func run(write: Bool, activateExisting: Bool = false, checkName: Bool = false) {
        guard !busy, foreground == .active, isCurrent else { return }
        // An unreadable optional profile cannot authorize enrollment or a
        // name claim. Recovery of a verified, active ID is independent of it.
        guard loaded || (!write && !checkName) else { return }
        let approvalStep = next
        let nameAtApproval = verifiedName
        let includeName = approvalStep.needsName && (write || checkName)
        guard !includeName || validName else { return }
        let requested = includeName ? label : nil
        if let requested {
            do {
                profile.domain = requested
                try saveProfile()
                guard try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID) == baseline else {
                    handleConflict(); return
                }
            } catch { handleConflict(); return }
        }
        let token = UUID(); generation = token; busy = true; notice = ""; editingName = false
        let session = ticket
        job = Task { @MainActor in
            let current: () -> Bool = {
                generation == token && !Task.isCancelled && pendingAccount == session.rootAccountID &&
                deferredAccount != session.rootAccountID && access.isCurrentIdentity(session, active: foreground != .background)
            }
            defer {
                if generation == token {
                    busy = false; job = nil; auth?.invalidate(); auth = nil
                    signingApproval?.invalidate(); signingApproval = nil
                }
            }
            do {
                try await requireForeground(token)
                let context = LAContext(); auth = context
                let device = try await Self.protectedWork {
                    guard let certificate = try PersonalIdentityStore.unlock(role: .wallet, context: context),
                          certificate.verify(), certificate.role == .wallet, certificate.identityID == session.identityID else {
                        throw SpyderAccountNetwork.Failure.changed
                    }
                    return IdentityConsensusPairing.deviceKey(certificate)
                }
                try await requireForeground(token)
                context.invalidate(); auth = nil
                let network = try SpyderAccountNetwork()
                let key = SpiderGenesisPolicy.pendingOperationKey(genesis: network.genesis, identity: session.identityID, device: device)
                var checks = 0
                var previousSubmission: SpyderEnrollmentStep?
                while current(), checks < 18 {
                    checks += 1
                    let state = try await network.status(identity: session.identityID, device: device, controller: nil, name: requested, stillCurrent: current)
                    try await requireForeground(token)
                    verifiedName = state.active_name.flatMap { try? IdentityNetworkOperation.label($0) }.map { $0 + ".spyder" }
                    guard state.active_name == nil || verifiedName != nil else { throw SpyderAccountNetwork.Failure.invalid }
                    completed = SpiderGenesisPolicy.completedNetworkStages(stage: state.stage, activeName: verifiedName)
                    let pending: SpiderGenesisPolicy.Pending?
                    do {
                        pending = try SpiderGenesisPolicy.Pending.read(key: key, validTarget: SpyderIdentityProfilePolicy.validIdentity)
                    } catch {
                        next = .blocked
                        notice = sidText("Не удалось проверить предыдущую заявку. Повторная отправка остановлена. Обратись в поддержку.", "Could not verify the previous request. Resubmission is blocked. Contact support.", "Avvalgi so‘rov tekshirilmadi. Qayta yuborish to‘xtatildi. Yordam xizmatiga murojaat qiling.")
                        return
                    }
                    if let previous = pending {
                        if previous.waiting(stage: state.stage, height: state.height, activeName: state.active_name,
                            confirmedRevocation: { target in state.devices?.contains { $0.key == target && $0.revoked_at != nil } == true }) {
                            next = .inspect
                            notice = sidText("Ждём подтверждения предыдущей заявки.", "Waiting for the previous request to be confirmed.", "Avvalgi so‘rov tasdiqlanishi kutilmoqda.")
                            if !write { return }
                            try await Task.sleep(nanoseconds: 2_000_000_000); continue
                        }
                        UserDefaults.standard.removeObject(forKey: key)
                        if previous.target == nil && previous.stage == state.stage && !(state.stage == "device_active" && state.active_name != nil) {
                            next = .inspect
                            notice = sidText("Срок заявки истёк. Проверь статус и подтверди новую заявку.", "The request expired. Check your status and approve a new request.", "So‘rov muddati tugadi. Holatni tekshirib yangi so‘rovni tasdiqlang.")
                            return
                        }
                    }
                    if state.stage == "device_blocked" {
                        next = .blocked
                        notice = sidText("Это устройство не имеет доступа к чатам. Проверь доверенные устройства в профиле или обратись в поддержку.", "This device cannot access chats. Check trusted devices in your profile or contact support.", "Bu qurilma chatlarga kira olmaydi. Profilda ishonchli qurilmalarni tekshiring yoki yordam xizmatiga murojaat qiling.")
                        return
                    }
                    if write, approvalStep == .device, state.stage == "device_missing", verifiedName != nameAtApproval {
                        next = .inspect
                        notice = sidText("Имя ID изменилось. Проверь его перед добавлением устройства.", "Your ID name changed. Check it before adding this device.", "ID nomi o‘zgardi. Qurilmani qo‘shishdan oldin uni tekshiring.")
                        return
                    }
                    if verifiedName != nil {
                        if let requested, verifiedName != requested + ".spyder" {
                            next = state.stage == "device_active" ? .activate : .inspect
                            notice = sidText("За этим ID уже закреплено другое имя. Проверь его перед входом.",
                                             "This ID already has a different name. Check it before continuing.",
                                             "Bu ID uchun boshqa nom biriktirilgan. Kirishdan oldin uni tekshiring.")
                            return
                        }
                    }
                    if state.stage == "device_active", verifiedName != nil {
                        next = .activate
                        guard write || activateExisting else {
                            notice = sidText("Имя и устройство подтверждены. Можно открыть чаты.", "Name and device confirmed. You can open chats.", "Nom va qurilma tasdiqlandi. Chatlarni ochishingiz mumkin.")
                            return
                        }
                        notice = ""
                        if !chat.isCandidateReady(for: session) {
                            let wallet = access
                            guard let attempt = chat.beginCandidateStartup(ticket: session, authorized: { [weak wallet] in
                                wallet?.isCurrentIdentity(session, active: true) == true
                            }) else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                            do {
                                try await SpyderMessengerStartup.activate(wallet: access, ticket: session, active: {
                                    current() && chat.ownsCandidateStartup(session, attempt: attempt)
                                })
                                try await requireForeground(token)
                                guard current(), chat.resumeCandidateStartup(ticket: session, attempt: attempt)
                                    else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                                await chat.refresh()
                                guard current(), chat.isCandidateReady(for: session)
                                    else { throw SpyderMessengerCutoverPolicy.Failure.unavailable }
                                chat.finishCandidateStartup(ticket: session, attempt: attempt, failed: false)
                            } catch {
                                if current() { chat.finishCandidateStartup(ticket: session, attempt: attempt, failed: true) }
                                throw error
                            }
                        }
                        guard current(), chat.isCandidateReady(for: session), let provider = SpyderMessengerCandidateRegistry.provider else {
                            throw SpyderMessengerCutoverPolicy.Failure.unavailable
                        }
                        let own = try await provider.profile()
                        try await requireForeground(token)
                        guard own.id == session.identityID, own.username == verifiedName,
                              chat.isCandidateReady(for: session), chat.activePersonaID == session.identityID,
                              chat.myUsername == verifiedName else {
                            chat.endCandidateSession(ticket: session)
                            throw SpyderAccountNetwork.Failure.changed
                        }
                        completed = 6; notice = ""
                        return
                    }

                    guard loaded else { next = .inspect; notice = ""; return }
                    switch state.stage {
                    case "unregistered": next = .register
                    case "device_missing": next = .device
                    case "device_active": next = .name
                    default: throw SpyderAccountNetwork.Failure.invalid
                    }
                    if next.needsName, let requested, state.name_available == false {
                        nameConflict(requested, device: device)
                        return
                    }
                    // Only a new ID explicitly authorizes the full chain. An
                    // existing ID can approve just its missing device or name.
                    let approved = approvalStep.permits(next, after: previousSubmission)
                    guard write, approved, !next.needsName || requested != nil else {
                        if next == .device {
                            notice = sidText("Spyder ID найден. Подтверди это устройство для доступа к чатам.", "Spyder ID found. Confirm this device to access chats.", "Spyder ID topildi. Chatlarga kirish uchun bu qurilmani tasdiqlang.")
                        } else if requested != nil && state.name_available == true {
                            notice = sidText("Имя пока свободно. Оно закрепится после подтверждения.", "This name is available until claimed. Confirm to request it.", "Nom hozircha bo‘sh. Tasdiqlangandan keyin sizga biriktiriladi.")
                        } else if next == .register {
                            notice = ""
                        } else {
                            notice = sidText("Устройство подтверждено. Чтобы открыть чаты, выбери свободное имя.", "Device confirmed. Choose an available name to open chats.", "Qurilma tasdiqlandi. Chatlarni ochish uchun bo‘sh nom tanlang.")
                        }
                        return
                    }
                    guard network.canSubmit else {
                        next = .blocked
                        notice = sidText("Эта сборка не поддерживает регистрацию. ID сохранён на устройстве.", "Registration is unavailable in this build. Your ID is on this device.", "Bu versiyada ro‘yxatdan o‘tish mavjud emas. ID qurilmada saqlangan.")
                        return
                    }
                    let name = state.stage == "device_active" ? requested : nil
                    notice = ""
                    let controller: String?
                    if state.stage == "unregistered" {
                        let root = LAContext(); auth = root
                        let reason = sidText("Подготовить регистрацию Spyder ID", "Prepare Spyder ID registration", "Spyder ID ni ro‘yxatdan o‘tkazishga tayyorlash")
                        controller = try await Self.protectedWork {
                            let words = try WalletVault.revealForSigning(id: session.rootAccountID, reason: reason, context: root)
                            try await self.requireForeground(token)
                            return try PersonalIdentityStore.networkController(phrase: words.joined(separator: " "))
                        }
                        try await requireForeground(token)
                        auth = nil
                    } else { controller = nil }
                    let prepared = try await network.status(identity: session.identityID, device: device, controller: controller, name: name, stillCurrent: current)
                    try await requireForeground(token)
                    guard prepared.stage == state.stage, prepared.active_name == state.active_name else { continue }
                    if let name {
                        // Availability can change between the initial proof and preparation.
                        if prepared.active_name != nil { continue }
                        if prepared.name_available == false {
                            nameConflict(name, device: device)
                            return
                        }
                        guard prepared.name_available == true else { throw SpyderAccountNetwork.Failure.invalid }
                    }
                    guard let payload = prepared.payload else {
                        next = .inspect
                        notice = sidText("Не удалось подготовить заявку. Проверь статус ещё раз.", "Could not prepare the request. Check your status again.", "So‘rov tayyorlanmadi. Holatni qayta tekshiring.")
                        return
                    }
                    guard loaded, (try? SpyderIdentityProfilePolicy.read(account: session.rootAccountID)) == baseline else {
                        handleConflict(); return
                    }
                    let approval = LAContext(); signingApproval = approval
                    defer {
                        approval.invalidate()
                        if generation == token { signingApproval = nil }
                    }
                    let reason: String
                    if let name {
                        reason = sidText("Подтвердить публичное имя \(name).spyder", "Confirm public name \(name).spyder", "Ochiq \(name).spyder nomini tasdiqlash")
                    } else if state.stage == "device_missing" {
                        reason = sidText("Добавить это устройство в Spyder ID", "Add this device to Spyder ID", "Bu qurilmani Spyder ID ga qo‘shish")
                    } else {
                        reason = sidText("Подтвердить бесплатную регистрацию Spyder ID", "Approve free Spyder ID registration", "Spyder ID ni bepul ro‘yxatdan o‘tkazishni tasdiqlash")
                    }
                    let allowed = try await approval.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
                    try await requireForeground(token)
                    guard allowed else {
                        notice = sidText("Подтверждение отменено. ID сохранён.", "Confirmation cancelled. Your ID is saved.", "Tasdiqlash bekor qilindi. ID saqlangan.")
                        return
                    }
                    let root = LAContext(); auth = root
                    let expectedGenesis = network.genesis
                    let signed = try await Self.protectedWork {
                        let words = try WalletVault.revealForSigning(id: session.rootAccountID, reason: reason, context: root)
                        try await self.requireForeground(token)
                        return try PersonalIdentityStore.signNetworkSetup(phrase: words.joined(separator: " "), payload: payload, expectedGenesis: expectedGenesis, expectedIdentity: session.identityID, expectedDevice: device, expectedName: name, height: prepared.height, context: approval)
                    }
                    try await requireForeground(token)
                    auth = nil
                    guard current(), foreground == .active else { throw CancellationError() }
                    guard loaded, (try? SpyderIdentityProfilePolicy.read(account: session.rootAccountID)) == baseline else {
                        handleConflict(); return
                    }
                    // Recheck after awaits so a second scene cannot overwrite a pending mutation.
                    guard UserDefaults.standard.object(forKey: key) == nil else {
                        next = .inspect
                        notice = sidText("Заявка уже отправлена на проверку. Проверь статус.", "A request is pending. Check its status.", "So‘rov kutilmoqda. Holatni tekshiring.")
                        return
                    }
                    UserDefaults.standard.set(try JSONEncoder().encode(SpiderGenesisPolicy.Pending(stage: state.stage, until: payload.valid_until)), forKey: key)
                    previousSubmission = next
                    next = .inspect
                    try await network.submit(signed, stillCurrent: current)
                    guard current() else { return }
                    notice = sidText("Заявка принята. Ждём подтверждения.", "Request received. Waiting for confirmation.", "So‘rov qabul qilindi. Tasdiqlanishi kutilmoqda.")
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
                if current() {
                    next = .inspect
                    notice = sidText("Подключение занимает больше времени. ID сохранён. Проверь статус позже.", "Setup is taking longer. Your ID is saved. Check again later.", "Ulanish ko‘proq vaqt olmoqda. ID saqlangan. Holatni keyinroq tekshiring.")
                }
            } catch {
                guard current() else { return }
                if error is CancellationError { reset(); return }
                reportFailure(error)
            }
        }
    }
}

private extension SpyderEnrollmentStep {
    var primaryTitle: String {
        switch self {
        case .inspect, .blocked: return sidText("Проверить снова", "Check again", "Qayta tekshirish")
        case .register: return sidText("Зарегистрировать Spyder ID", "Register Spyder ID", "Spyder ID ni ro‘yxatdan o‘tkazish")
        case .device: return sidText("Подтвердить устройство", "Confirm this device", "Qurilmani tasdiqlash")
        case .name: return sidText("Подтвердить имя", "Confirm name", "Nomni tasdiqlash")
        case .activate: return sidText("Открыть чаты", "Open chats", "Chatlarni ochish")
        }
    }
}
#endif
