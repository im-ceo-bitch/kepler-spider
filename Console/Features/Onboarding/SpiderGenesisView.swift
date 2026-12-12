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
    @Environment(\.scenePhase) private var phase
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    let ticket: SpyderIdentitySessionTicket
    @State private var profile = SpiderGenesisPolicy.Profile()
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
    private var label: String? { try? IdentityNetworkOperation.label(profile.domain) }
    private var stages: [String] { [sidText("Создание приватной идентичности", "Create private identity"), sidText("Регистрация Spider ID в блокчейне", "Register Spider ID on blockchain"), sidText("Регистрация доверенного устройства", "Enroll trusted device"), sidText("Подтверждение имени .spyder", "Confirm .spyder name"), sidText("Настройка защищённой связи", "Prepare secure communication"), sidText("Запуск коммуникационного движка", "Activate communication engine")] }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 12) {
                    Image("SpyderLaunchLogo").renderingMode(.template).resizable().scaledToFit().frame(width: 72, height: 72).foregroundStyle(WalletTheme.accent).accessibilityHidden(true)
                    Text("SPIDER GENESIS").font(.caption.weight(.semibold)).tracking(2).foregroundStyle(WalletTheme.secondary)
                    Text(completed == 6 ? sidText("Твой Spider ID готов", "Your Spider ID is ready") : sidText("Создаём твою цифровую идентичность", "Creating your digital identity"))
                        .font(.largeTitle.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Text(sidText("Не просто аккаунт на сервере. Собственная криптографическая идентичность в проверяемой сети.", "Not just a server account. Your own cryptographic identity on a verifiable network.")).font(.subheadline).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity)
                if completed < 4 { profileForm }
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
                            }.accessibilityElement(children: .combine).accessibilityValue(index < completed ? sidText("Подтверждено", "Confirmed") : sidText("Ожидает", "Pending"))
                        }
                        ProgressView(value: Double(completed), total: 6).tint(WalletTheme.accent)
                        Text(sidText("Завершено \(completed) из 6 этапов", "\(completed) of 6 stages complete")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(sidText("Стоимость для тебя", "Cost to you")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    Text(verbatim: "$0.00").font(.largeTitle.weight(.semibold))
                    Text(sidText("Регистрация в сети бесплатна. Не нужны SPD, комиссии или финансовый кошелёк.", "Network registration is free. No SPD, fees or financial wallet required.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
                if completed == 6 {
                    Text(sidText("ID, устройство и имя подтверждены сетью. Защищённый движок запущен. Доставка между устройствами проверяется отдельно.", "Identity, device and name are verified by the network. The secure engine is running. Peer delivery is verified separately.")).font(.subheadline)
                    Button(sidText("Настроить восстановление", "Set up recovery")) { showRecovery = true }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    Button(sidText("Начать общение", "Start messaging")) {
                        guard access.isCurrentIdentity(ticket, active: phase != .background), SpyderMessengerCandidateRegistry.provider != nil else { reset(); return }
                        pendingAccount = ""
                    }.buttonStyle(SpyderActionButtonStyle())
                } else {
                    Button(sidText("Продолжить регистрацию", "Continue registration")) { run(write: true) }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || !loaded)
                    Button(sidText("Проверить сеть", "Check network")) { run(write: false) }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(busy || !loaded)
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas.ignoresSafeArea()).foregroundStyle(WalletTheme.ink)
        .sheet(isPresented: $showRecovery) { NavigationStack { SpiderRecoveryPhraseView() } }
        .onAppear { load(); if !busy && completed != 6 { run(write: false) } }
        .onDisappear { cancel() }
        .onChange(of: ticket.epoch) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: access.unlocked) { _, value in if !value { reset() } }
        .onChange(of: profile.domain) { _, _ in availableName = nil }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { @MainActor in
                guard let bytes = try? await item.loadTransferable(type: Data.self), bytes.count <= 20 * 1024 * 1024,
                      let image = UIImage(data: bytes), photo == item, phase != .background,
                      access.isCurrentIdentity(ticket, active: true) else { return }
                let size = CGSize(width: 256, height: 256)
                let scale = min(size.width / max(1, image.size.width), size.height / max(1, image.size.height))
                let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let renderer = UIGraphicsImageRenderer(size: target)
                let small = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
                if let data = small.jpegData(compressionQuality: 0.8), let url = try? avatarURL() {
                    do { try data.write(to: url, options: [.atomic, .completeFileProtection]); avatar = small }
                    catch { notice = sidText("Не удалось сохранить фотографию.", "Could not save the photo.") }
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
            }.disabled(busy)
            TextField(sidText("Имя (необязательно)", "Name (optional)"), text: $profile.name).textContentType(.name).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            HStack {
                TextField(sidText("Имя пользователя", "Username"), text: $profile.domain).textInputAutocapitalization(.never).autocorrectionDisabled()
                Text(verbatim: ".spyder").foregroundStyle(WalletTheme.secondary)
            }.padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if let availableName, availableName == label { Label(sidText("Доступно на проверенной высоте", "Available at verified height"), systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.green) }
            TextField(sidText("О себе (необязательно)", "About (optional)"), text: $profile.bio, axis: .vertical).lineLimit(2...4).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            if label != nil && verifiedName == nil {
                Button(sidText("Проверить доступность имени", "Check name availability")) { run(write: false) }.buttonStyle(SpyderActionButtonStyle(.secondary))
            }
            Text(sidText("Имя .spyder публично. Фото, имя профиля и описание пока сохраняются только на этом устройстве. 3–32 латинские буквы, цифры или дефис внутри имени.", "Your .spyder name is public. Photo, display name and bio are stored on this device only for now. Use 3–32 Latin letters, digits or an internal hyphen.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.disabled(busy)
    }
    private func avatarURL() throws -> URL {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("SpiderGenesis", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var protectedFolder = folder
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protectedFolder.setResourceValues(values)
        return folder.appendingPathComponent(ticket.identityID + ".jpg")
    }
    private func load() {
        guard !loaded else { return }
        if let data = UserDefaults.standard.data(forKey: SpiderGenesisPolicy.profileKey(account: ticket.rootAccountID)), let saved = try? JSONDecoder().decode(SpiderGenesisPolicy.Profile.self, from: data) { profile = saved }
        if let url = try? avatarURL() { avatar = UIImage(contentsOfFile: url.path) }
        loaded = true
    }
    private func saveProfile() throws {
        profile.name = String(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        profile.bio = String(profile.bio.prefix(160))
        profile.domain = String(profile.domain.prefix(64))
        UserDefaults.standard.set(try JSONEncoder().encode(profile), forKey: SpiderGenesisPolicy.profileKey(account: ticket.rootAccountID))
    }
    private func cancel() { generation = UUID(); job?.cancel(); job = nil; auth?.invalidate(); auth = nil; busy = false }
    private func reset() { cancel(); completed = 1; verifiedName = nil; availableName = nil; notice = sidText("Проверь состояние сети, чтобы продолжить.", "Check network status to continue.") }
    private func run(write: Bool) {
        guard !busy, access.isCurrentIdentity(ticket, active: phase != .background), pendingAccount == ticket.rootAccountID else { return }
        if write && !profile.domain.isEmpty && label == nil { notice = sidText("Проверь формат имени .spyder.", "Check the .spyder name format."); return }
        do { try saveProfile() } catch { notice = sidText("Не удалось сохранить профиль.", "Could not save profile."); return }
        let token = UUID(); generation = token; busy = true; notice = ""; availableName = nil
        let requested = label
        let session = ticket
        job = Task { @MainActor in
            let current: () -> Bool = { generation == token && !Task.isCancelled && pendingAccount == session.rootAccountID && access.isCurrentIdentity(session, active: phase != .background) }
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
                    completed = SpiderGenesisPolicy.completedNetworkStages(stage: state.stage, activeName: state.active_name)
                    verifiedName = state.active_name.flatMap { try? IdentityNetworkOperation.label($0) }.map { $0 + ".spyder" }
                    if state.name_available == true { availableName = requested }
                    else { availableName = nil }
                    
                    if let data = UserDefaults.standard.data(forKey: key) {
                        // Corrupted metadata fails closed rather than issuing a duplicate write.
                        let previous = try JSONDecoder().decode(SpiderGenesisPolicy.Pending.self, from: data)
                        if previous.waiting(stage: state.stage, height: state.height, activeName: state.active_name) {
                            notice = sidText("Ожидаем финализации операции на блокчейне.", "Waiting for blockchain finality.")
                            if !write { return }
                            try await Task.sleep(nanoseconds: 2_000_000_000); continue
                        }
                        UserDefaults.standard.removeObject(forKey: key)
                        if previous.stage == state.stage && !(state.stage == "device_active" && state.active_name != nil) {
                            notice = sidText("Срок предыдущей операции истёк. Продолжи регистрацию повторно.", "The previous operation expired. Continue registration again."); return
                        }
                    }
                    if state.stage == "device_blocked" { notice = sidText("Устройство отозвано или имеет неподходящую роль. Нужна отдельная процедура восстановления.", "Device revoked or wrong role. A separate recovery procedure is required."); return }
                    if state.stage == "device_active", verifiedName != nil {
                        guard write else { notice = sidText("Имя подтверждено. Продолжи для запуска защищённой связи.", "Name verified. Continue to activate secure communication."); return }
                        if SpyderMessengerCandidateRegistry.provider == nil {
                            try await SpyderMessengerStartup.activate(wallet: access, ticket: session, active: { phase != .background && generation == token })
                        }
                        guard current(), let provider = SpyderMessengerCandidateRegistry.provider else { return }
                        let own = try await provider.profile()
                        guard current(), own.id == session.identityID, own.username == verifiedName else { throw SpyderAccountNetwork.Failure.changed }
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
