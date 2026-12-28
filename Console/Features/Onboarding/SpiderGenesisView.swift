#if SPYDER_MESSENGER_V2
import SwiftUI
import LocalAuthentication
import SpyderCore
import UIKit
import PhotosUI

/// Resumable first-account enrollment. Only public profile drafts and operation
/// expiry metadata persist; root material remains in the authenticated Keychain.
@MainActor struct SpiderGenesisView: View {
    @EnvironmentObject private var access: WalletAccess
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var deferredAccount = ""
    let ticket: SpyderIdentitySessionTicket
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var baseline = SpiderGenesisPolicy.Profile()
    @State private var avatarBytes: Data?
    @State private var avatarReadable = false
    @State private var photo: PhotosPickerItem?
    @State private var avatar: UIImage?
    @State private var loaded = false
    @State private var busy = false
    @State private var completed = 1
    @State private var verifiedName: String?
    @State private var availableName: String?
    @State private var notice = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var auth: LAContext?
    @State private var showRecovery = false
    @State private var needsResumeCheck = false
    @State private var handedOff = false
    private var label: String? { try? IdentityNetworkOperation.label(profile.domain) }
    private var stages: [String] { [sidText("Создание приватной идентичности", "Create private identity"), sidText("Регистрация Spider ID в блокчейне", "Register Spider ID on blockchain"), sidText("Регистрация доверенного устройства", "Enroll trusted device"), sidText("Подтверждение имени .spyder", "Confirm .spyder name"), sidText("Настройка защищённой связи", "Prepare secure communication"), sidText("Запуск коммуникационного движка", "Activate communication engine")] }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    SpyderGenesisMark(progress: completed, total: 6)
                    Text("SPYDER GENESIS").font(.caption.weight(.semibold)).tracking(2).foregroundStyle(WalletTheme.secondary)
                    Label(sidText("Тестовая сеть", "Test network"), systemImage: "network")
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    Text(completed == 6 ? sidText("Твой Spider ID готов", "Your Spider ID is ready") : sidText("Создаём твою цифровую идентичность", "Creating your digital identity"))
                        .font(.largeTitle.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Text(sidText("Не просто аккаунт на сервере. Собственная криптографическая идентичность в проверяемой сети.", "Not just a server account. Your own cryptographic identity on a verifiable network.")).font(.subheadline).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity)
                if completed < 4 && loaded { profileForm }
                if let verifiedName {
                    Label(verifiedName, systemImage: "at").font(.title2.weight(.semibold)).textSelection(.enabled)
                }
                WalletCard {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(stages.indices, id: \.self) { index in
                            HStack(alignment: .top, spacing: 12) {
                                if index == completed && busy { ProgressView().tint(WalletTheme.accent) }
                                else { Image(systemName: index < completed ? "checkmark.circle.fill" : "circle").foregroundStyle(index < completed ? Color.green : WalletTheme.secondary) }
                                Text(stages[index]).font(.subheadline.weight(.medium))
                                Spacer(minLength: 0)
                            }.accessibilityElement(children: .ignore)
                                .accessibilityLabel(stages[index])
                                .accessibilityValue(index < completed ? sidText("Подтверждено", "Confirmed", "Tasdiqlandi")
                                    : index == completed && busy ? sidText("В процессе", "In progress", "Jarayonda")
                                    : sidText("Ожидает", "Pending", "Kutilmoqda"))
                        }
                        ProgressView(value: Double(completed), total: 6).tint(WalletTheme.accent)
                        Text(sidText("Завершено \(completed) из 6 этапов", "\(completed) of 6 stages complete", "6 bosqichdan \(completed) tasi yakunlandi")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label(sidText("Регистрация без оплаты", "No payment required", "Ro‘yxatdan o‘tish bepul"), systemImage: "checkmark.shield")
                        .font(.headline)
                    Text(sidText("В текущей тестовой сети регистрация не требует покупки SPD или финансового кошелька.", "Registration on the current test network does not require buying SPD or creating a financial wallet.", "Joriy sinov tarmog‘ida SPD sotib olish yoki moliyaviy hamyon ochish talab qilinmaydi."))
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
                if completed == 6 {
                    Text(sidText("ID, устройство и имя подтверждены сетью. Защищённый движок запущен. Доставка между устройствами проверяется отдельно.", "Identity, device and name are verified by the network. The secure engine is running. Peer delivery is verified separately.")).font(.subheadline)
                    Button(sidText("Настроить восстановление", "Set up recovery")) { showRecovery = true }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    Button(sidText("Продолжить в Spyder", "Continue to Spyder")) {
                        guard access.isCurrentIdentity(ticket, active: phase != .background),
                              pendingAccount == ticket.rootAccountID, chat.isCandidateReady(for: ticket),
                              chat.myUsername == verifiedName else { reset(); return }
                        // The same runtime lease continues into the main app.
                        // No second provider or duplicate encrypted DB open.
                        handedOff = true; deferredAccount = ""; pendingAccount = ""
                    }.buttonStyle(SpyderActionButtonStyle())
                } else {
                    Button(sidText("Продолжить регистрацию", "Continue registration")) { run(write: true) }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || !loaded)
                    Button(sidText("Проверить сеть", "Check network")) { run(write: false) }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(busy || !loaded)
                    if busy {
                        Button(sidText("Приостановить", "Pause")) {
                            reset()
                            notice = sidText("Проверка приостановлена. Локальный ID сохранён. Перед повторной отправкой проверим предыдущие операции.", "Verification paused. Your local ID is saved. Previous operations will be checked before resubmission.")
                        }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                    }
                    if !busy {
                        Button(sidText("Настроить восстановление", "Set up recovery")) { showRecovery = true }
                            .buttonStyle(SpyderActionButtonStyle(.tertiary))
                        Button(sidText("Продолжить локально", "Continue locally", "Mahalliy rejimda davom etish")) { continueLocally() }
                            .buttonStyle(SpyderActionButtonStyle(.secondary))
                        Text(sidText("Профиль, черновики пространств, локальные визитки, подписи устройства и Spider Pass доступны до регистрации. Чаты и публикация потребуют подтверждения сети.", "Profile, space drafts, local cards, device signatures and Spider Pass are available before registration. Chats and publishing require network confirmation.", "Profil, makon qoralamalari, mahalliy kartalar, qurilma imzolari va Spider Pass ro‘yxatdan oldin mavjud. Chat va e’lon uchun tarmoq tasdig‘i kerak."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                    Text(sidText("Можно закрыть приложение и вернуться: при следующей проверке прогресс восстановится по состоянию сети. Имя не считается зарегистрированным до финализации.", "You can close the app and return: the next check restores progress from the network. Your name is not registered until finality."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas.ignoresSafeArea()).foregroundStyle(WalletTheme.ink)
        .privacySensitive().modifier(SIDPrivacyShield())
        .accessibilityHidden(phase != .active)
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showRecovery) { NavigationStack { SpiderRecoveryPhraseView() } }
        .onAppear { load(); if phase == .active, loaded, !busy && completed != 6 { run(write: false) } }
        .onDisappear {
            cancel()
            if !handedOff, pendingAccount == ticket.rootAccountID { chat.endCandidateSession(ticket: ticket) }
        }
        .onChange(of: ticket.epoch) { _, _ in reset() }
        .onChange(of: phase) { _, value in
            if value == .background {
                if loaded, access.isCurrentIdentity(ticket, active: true) { try? saveProfile() }
                needsResumeCheck = true; reset()
            } else if value == .active, needsResumeCheck {
                needsResumeCheck = false
                if loaded, !busy, access.isCurrentIdentity(ticket, active: true) { run(write: false) }
            }
        }
        .onChange(of: access.unlocked) { _, value in if !value { reset() } }
        .onChange(of: chat.candidateReady) { _, ready in
            if !ready, completed == 6, pendingAccount == ticket.rootAccountID { reset() }
        }
        .onChange(of: profile.domain) { _, _ in availableName = nil }
        .onChange(of: photo) { _, item in
            guard let item, avatarReadable else { return }
            let token = generation
            let expected = avatarBytes
            Task { @MainActor in
                do {
                    guard let bytes = try await item.loadTransferable(type: Data.self),
                          generation == token, photo == item, phase == .active,
                          pendingAccount == ticket.rootAccountID, deferredAccount != ticket.rootAccountID,
                          access.isCurrentIdentity(ticket, active: true) else { return }
                    let data = try await SpyderIdentityAvatarStore.preparePhoto(bytes)
                    guard generation == token, photo == item, !Task.isCancelled, phase == .active,
                          pendingAccount == ticket.rootAccountID, deferredAccount != ticket.rootAccountID,
                          access.isCurrentIdentity(ticket, active: true) else { return }
                    try SpyderIdentityAvatarStore.save(identity: ticket.identityID, expected: expected, replacement: data)
                    avatarBytes = data; avatar = SpyderIdentityAvatarStore.image(data)
                } catch {
                    if generation == token, photo == item { notice = sidText("Не удалось сохранить фотографию.", "Could not save the photo.") }
                }
            }
        }
    }
    private var profileForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(sidText("Твой профиль", "Your profile")).font(.title2.bold())
            PhotosPicker(selection: $photo, matching: .images) {
                HStack {
                    if let avatar { Image(uiImage: avatar).resizable().scaledToFill().frame(width: 52, height: 52).clipShape(Circle()) }
                    else { Image(systemName: "person.crop.circle.badge.plus").font(.largeTitle) }
                    Text(sidText("Фото профиля", "Profile photo"))
                }.frame(minHeight: 52)
            }.disabled(busy || !avatarReadable)
            TextField(sidText("Имя (необязательно)", "Name (optional)"), text: $profile.name).textContentType(.name).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            HStack {
                TextField(sidText("Имя пользователя", "Username"), text: $profile.domain).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text(verbatim: ".spyder").foregroundStyle(WalletTheme.secondary)
            }.padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if let availableName, availableName == label { Label(sidText("Доступно на проверенной высоте", "Available at verified height"), systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.green) }
            TextField(sidText("О себе (необязательно)", "About (optional)"), text: $profile.bio, axis: .vertical).lineLimit(2...4).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if profile.name.count > SpyderIdentityProfilePolicy.maxName || profile.bio.count > SpyderIdentityProfilePolicy.maxBio || profile.domain.count > 64 {
                Label(sidText("Проверь длину полей. Имя до 40 символов, описание до 160, имя .spyder до 32.", "Check field lengths. Use up to 40 characters for the name, 160 for the bio and 32 for the .spyder name.", "Ism 40, tavsif 160, .spyder nomi 32 belgidan oshmasin."), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(WalletTheme.accentText)
            }
            if label != nil && verifiedName == nil {
                Button(sidText("Проверить доступность имени", "Check name availability")) { run(write: false) }.buttonStyle(SpyderActionButtonStyle(.secondary))
            }
            Text(sidText("Имя .spyder публично. Фото, имя профиля и описание пока сохраняются только на этом устройстве. 3–32 латинские буквы, цифры или дефис внутри имени.", "Your .spyder name is public. Photo, display name and bio are stored on this device only for now. Use 3–32 Latin letters, digits or an internal hyphen.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.disabled(busy)
    }
    private func load() {
        guard !loaded else { return }
        do {
            profile = try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID)
            baseline = profile; loaded = true
        } catch {
            notice = sidText("Не удалось прочитать сохранённый профиль. Локальные данные не перезаписаны.", "Could not read the saved profile. Local data was not overwritten.")
            return
        }
        do {
            avatarBytes = try SpyderIdentityAvatarStore.read(identity: ticket.identityID)
            avatar = SpyderIdentityAvatarStore.image(avatarBytes)
            avatarReadable = true
        } catch { avatarReadable = false }
    }
    private func saveProfile() throws {
        guard loaded else { throw SpyderIdentityProfilePolicy.Failure.corrupt }
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        baseline = try SpyderIdentityProfilePolicy.saveGenesis(account: ticket.rootAccountID, expected: baseline, draft: profile)
    }
    private func continueLocally() {
        guard !busy, access.isCurrentIdentity(ticket, active: phase == .active),
              pendingAccount == ticket.rootAccountID else { return }
        // Do not erase a corrupted saved profile or claim that it was recovered.
        if loaded {
            do { try saveProfile() }
            catch { notice = sidText("Не удалось сохранить изменения профиля. Проверь введённые данные и попробуй снова.", "Could not save profile changes. Check the entered data and try again."); return }
        }
        cancel()
        chat.endCandidateSession(ticket: ticket)
        deferredAccount = ticket.rootAccountID // Keep pendingAccount intact.
    }
    private func cancel() { generation = UUID(); job?.cancel(); job = nil; auth?.invalidate(); auth = nil; busy = false }
    private func reset() {
        cancel(); chat.endCandidateSession(ticket: ticket)
        completed = 1; verifiedName = nil; availableName = nil
        notice = sidText("Проверь состояние сети, чтобы продолжить.", "Check network status to continue.")
    }
    private func run(write: Bool) {
        guard !busy, loaded, access.isCurrentIdentity(ticket, active: phase != .background), pendingAccount == ticket.rootAccountID, deferredAccount != ticket.rootAccountID else { return }
        if write && !profile.domain.isEmpty && label == nil { notice = sidText("Проверь формат имени .spyder.", "Check the .spyder name format."); return }
        do { try saveProfile() } catch { notice = sidText("Не удалось сохранить профиль.", "Could not save profile."); return }
        let token = UUID(); generation = token; busy = true; notice = ""; availableName = nil
        let requested = label
        let session = ticket
        job = Task { @MainActor in
            let current: () -> Bool = { generation == token && !Task.isCancelled && pendingAccount == session.rootAccountID && deferredAccount != session.rootAccountID && access.isCurrentIdentity(session, active: phase != .background) }
            defer { if generation == token { busy = false; job = nil; auth?.invalidate(); auth = nil } }
            do {
                let context = LAContext(); auth = context
                guard let certificate = try PersonalIdentityStore.unlock(role: .wallet, context: context), certificate.verify(), certificate.identityID == session.identityID, current() else { throw SpyderAccountNetwork.Failure.changed }
                context.invalidate(); auth = nil
                let device = IdentityConsensusPairing.deviceKey(certificate)
                let network = try SpyderAccountNetwork()
                let key = SpiderGenesisPolicy.pendingOperationKey(genesis: network.genesis, identity: session.identityID, device: device)
                var checks = 0
                var submissions = 0
                while current(), checks < 18 {
                    checks += 1
                    let state = try await network.status(identity: session.identityID, device: device, controller: nil, name: requested, stillCurrent: current)
                    guard current() else { return }
                    verifiedName = state.active_name.flatMap { try? IdentityNetworkOperation.label($0) }.map { $0 + ".spyder" }
                    guard state.active_name == nil || verifiedName != nil else { throw SpyderAccountNetwork.Failure.invalid }
                    completed = SpiderGenesisPolicy.completedNetworkStages(stage: state.stage, activeName: verifiedName)
                    if state.name_available == true { availableName = requested }
                    else { availableName = nil }
                    
                    let pending: SpiderGenesisPolicy.Pending?
                    do {
                        pending = try SpiderGenesisPolicy.Pending.read(key: key, validTarget: SpyderIdentityProfilePolicy.validIdentity)
                    } catch {
                        notice = sidText("Запись ожидающей операции повреждена. Повторная отправка заблокирована. Обратись в поддержку.", "Pending operation metadata is damaged. Resubmission is blocked. Contact support.", "Kutilayotgan amal yozuvi shikastlangan. Qayta yuborish bloklandi. Yordam xizmatiga murojaat qiling.")
                        return
                    }
                    if let previous = pending {
                        if previous.waiting(stage: state.stage, height: state.height, activeName: state.active_name,
                            confirmedRevocation: { target in state.devices?.contains { $0.key == target && $0.revoked_at != nil } == true }) {
                            notice = sidText("Ожидаем финализации операции на блокчейне.", "Waiting for blockchain finality.")
                            if !write { return }
                            try await Task.sleep(nanoseconds: 2_000_000_000); continue
                        }
                        UserDefaults.standard.removeObject(forKey: key)
                        if previous.target == nil && previous.stage == state.stage && !(state.stage == "device_active" && state.active_name != nil) {
                            notice = sidText("Срок предыдущей операции истёк. Продолжи регистрацию повторно.", "The previous operation expired. Continue registration again."); return
                        }
                    }
                    if state.stage == "device_blocked" { notice = sidText("Устройство отозвано или имеет неподходящую роль. Нужна отдельная процедура восстановления.", "Device revoked or wrong role. A separate recovery procedure is required."); return }
                    if state.stage == "device_active", verifiedName != nil {
                        guard write else { notice = sidText("Имя подтверждено. Продолжи для запуска защищённой связи.", "Name verified. Continue to activate secure communication."); return }
                        if !chat.isCandidateReady(for: session) {
                            let wallet = access
                            guard let attempt = chat.beginCandidateStartup(ticket: session, authorized: { [weak wallet] in
                                wallet?.isCurrentIdentity(session, active: true) == true
                            }) else { throw SpyderMessengerCutoverPolicy.Failure.contextChanged }
                            do {
                                try await SpyderMessengerStartup.activate(wallet: access, ticket: session, active: {
                                    current() && chat.ownsCandidateStartup(session, attempt: attempt)
                                })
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
                        guard current(), chat.isCandidateReady(for: session), let provider = SpyderMessengerCandidateRegistry.provider else { return }
                        let own = try await provider.profile()
                        guard current(), own.id == session.identityID, own.username == verifiedName else {
                            chat.endCandidateSession(ticket: session)
                            throw SpyderAccountNetwork.Failure.changed
                        }
                        // Startup verifies chain/name, installs local binding, prepares
                        // Signal and starts configured listeners. It does not prove delivery.
                        completed = 6; notice = ""; UINotificationFeedbackGenerator().notificationOccurred(.success); return
                    }
                    guard ["unregistered", "device_missing", "device_active"].contains(state.stage) else { throw SpyderAccountNetwork.Failure.invalid }
                    guard write else {
                        if state.name_available == false { notice = sidText("Имя недоступно. Выбери другое.", "Name unavailable. Choose another."); return }
                        notice = state.name_available == true ? sidText("Имя доступно на проверенной высоте. Оно будет закреплено после финализации.", "Name available at verified height. Ownership requires finality.") : sidText("Состояние проверено. Проверка имени станет доступна после регистрации устройства.", "State verified. Name availability can be checked after device enrollment.")
                        return
                    }
                    guard network.canSubmit else { notice = sidText("В этой сборке не настроен узел отправки операций.", "Operation submission is not configured in this build."); return }
                    guard submissions < 3 else { break }
                    let name = state.stage == "device_active" ? requested : nil
                    if state.stage == "device_active" && name == nil { notice = sidText("Выбери свободное имя .spyder.", "Choose an available .spyder name."); return }
                    if state.stage == "device_active", state.name_available == false { notice = sidText("Имя занято. Выбери другое.", "Name unavailable. Choose another."); return }
                    let controller: String? = try {
                        guard state.stage == "unregistered" else { return nil }
                        let root = LAContext(); auth = root; defer { root.invalidate(); auth = nil }
                        let words = try WalletVault.revealForSigning(id: session.rootAccountID, reason: "Spider ID", context: root)
                        guard current() else { throw CancellationError() }
                        return try PersonalIdentityStore.networkController(phrase: words.joined(separator: " "))
                    }()
                    let prepared = try await network.status(identity: session.identityID, device: device, controller: controller, name: name, stillCurrent: current)
                    guard current() else { return }
                    guard prepared.stage == state.stage else { continue }
                    guard let payload = prepared.payload else { notice = sidText("Операция недоступна на проверенной высоте. Проверь имя и сеть.", "Operation unavailable at verified height. Check name and network."); return }
                    let approval = LAContext(); auth = approval; defer { approval.invalidate(); auth = nil }
                    guard try await approval.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: sidText("Подтвердить бесплатную регистрацию Spider ID", "Approve free Spider ID registration")), current() else { return }
                    let signed: Data = try {
                        let root = LAContext(); defer { root.invalidate() }
                        let words = try WalletVault.revealForSigning(id: session.rootAccountID, reason: "Spider ID", context: root)
                        guard current() else { throw CancellationError() }
                        return try PersonalIdentityStore.signNetworkSetup(phrase: words.joined(separator: " "), payload: payload, expectedGenesis: network.genesis, expectedIdentity: session.identityID, expectedDevice: device, expectedName: name, height: prepared.height, context: approval)
                    }()
                    guard current() else { return }
                    // Recheck after awaits so a second scene cannot overwrite a pending mutation.
                    guard UserDefaults.standard.object(forKey: key) == nil else {
                        notice = sidText("Уже есть ожидающая операция. Проверь состояние сети.", "An operation is pending. Check network status.", "Amal kutilmoqda. Tarmoq holatini tekshiring.")
                        return
                    }
                    UserDefaults.standard.set(try JSONEncoder().encode(SpiderGenesisPolicy.Pending(stage: state.stage, until: payload.valid_until)), forKey: key)
                    submissions += 1
                    try await network.submit(signed, stillCurrent: current)
                    guard current() else { return }
                    notice = sidText("Операция принята узлом. Ожидаем подтверждения блокчейна.", "Operation accepted by node. Waiting for blockchain confirmation.")
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
                if current() { notice = sidText("Прогресс сохранён. Продолжи после синхронизации сети.", "Progress saved. Continue after network synchronization.") }
            } catch {
                guard current() else { return }
                notice = sidText("Не удалось завершить этап. Локальный ID сохранён. Проверь подключение и повтори проверку; отправленные операции не дублируются до проверки срока действия.", "Could not complete the stage. Your local ID is saved. Check connectivity and retry; submitted operations are not duplicated before expiry is checked.")
            }
        }
    }
}
#endif
