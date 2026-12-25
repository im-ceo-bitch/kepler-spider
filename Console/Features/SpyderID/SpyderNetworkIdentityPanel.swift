#if SPYDER_MESSENGER_V2
import SwiftUI
import LocalAuthentication
import SpyderCore

/// Network status is independent of the local vault and finance service.
/// Never show a successful enrollment based on a submitted operation.
@MainActor struct SpyderNetworkIdentityPanel: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    let identity: String
    let device: String
    @State private var status: SpyderAccountNetwork.Status?
    @State private var requestedName = ""
    @State private var notice: String?
    @State private var busy = false
    @State private var task: Task<Void, Never>?
    @State private var authContext: LAContext?
    @State private var generation = UUID()
    @State private var submissionEnabled = false
    @State private var pending = false
    @State private var revokeTarget: String?
    @State private var confirmRevoke = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            Label(sidText("Сетевой Spyder ID", "Network Spyder ID"), systemImage: "network").font(.headline)
            Text(sidText("Экспериментальная сеть", "Experimental network")).font(.footnote).foregroundStyle(WalletTheme.secondary)
            if let status {
                Text(stageTitle(status.stage)).font(.subheadline.weight(.medium))
                Text(sidText("Проверено на высоте \(status.height)", "Verified at height \(status.height)", "\(status.height)-blok balandligida tekshirildi")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let name = status.active_name { Text(name).font(.title3.weight(.semibold)).textSelection(.enabled) }
                if status.stage == "device_active", status.active_name == nil {
                    TextField(sidText("Публичное имя .spyder", "Public .spyder name"), text: $requestedName)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy || pending)
                    Text(sidText("3–32 латинских буквы, цифры или внутренний дефис. Имя публично.", "3–32 Latin letters, digits or interior hyphens. Your name is public.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                if let devices = status.devices {
                    Divider()
                    Label(sidText("Доверенные устройства", "Trusted devices"), systemImage: "iphone.and.arrow.forward").font(.headline)
                    Text(sidText("Состояние на проверенной высоте. Отзыв необратим; для повторного входа потребуется новый ключ устройства. Отзыв не стирает данные на потерянном устройстве.", "State at the verified height. Revocation is permanent; enrollment requires a new device key. Revocation does not erase data on a lost device.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    ForEach(devices) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.key == device ? sidText("Это устройство", "This device") : sidText("Устройство", "Device")).font(.subheadline.weight(.medium))
                            Text(item.key).font(.caption.monospaced()).textSelection(.enabled)
                            Text(item.revoked_at != nil ? sidText("Отозвано", "Revoked") : sidText("Активно · \(item.role)", "Active · \(item.role)", "Faol · \(item.role)")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                            if item.key != device, item.revoked_at == nil, item.role == "wallet", status.stage == "device_active", submissionEnabled {
                                Button(role: .destructive) { revokeTarget = item.key; confirmRevoke = true } label: { Label(sidText("Отозвать устройство", "Revoke device"), systemImage: "minus.circle") }.frame(minHeight: 44).disabled(busy || pending)
                            }
                        }
                    }
                }
                if submissionEnabled, !pending, status.stage == "unregistered" || status.stage == "device_missing" || (status.stage == "device_active" && status.active_name == nil) {
                    Button(action: { start(write: true) }) {
                        Text(status.stage == "device_active" ? sidText("Зарегистрировать имя", "Register name") : sidText("Продолжить регистрацию", "Continue registration"))
                    }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || (status.stage == "device_active" && (try? IdentityNetworkOperation.label(requestedName)) == nil))
                }
            }
            Button(action: { start(write: false) }) { Label(sidText("Проверить состояние сети", "Check network status"), systemImage: "arrow.clockwise") }
                .buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(busy)
            if busy { ProgressView().accessibilityLabel(sidText("Проверка сети", "Checking network")) }
            if let notice { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
        }
        .confirmationDialog(sidText("Отозвать доступ устройства?", "Revoke device access?"), isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button(sidText("Отозвать", "Revoke"), role: .destructive) { if let target = revokeTarget { start(write: true, target: target) }; revokeTarget = nil }
            Button(sidText("Отмена", "Cancel"), role: .cancel) { revokeTarget = nil }
        } message: {
            Text(sidText("Это необратимая операция для выбранного ключа. \(revokeTarget ?? "")", "This is permanent for the selected key. \(revokeTarget ?? "")", "Tanlangan kalit uchun bu operatsiyani qaytarib bo‘lmaydi. \(revokeTarget ?? "")"))
        }
        .onAppear { start(write: false) }
        .onDisappear { reset() }
        .onChange(of: wallet.identitySessionEpoch) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
    }
    private func stageTitle(_ stage: String) -> String {
        switch stage {
        case "unregistered": return sidText("ID не зарегистрирован на проверенной высоте", "ID not registered at the verified height")
        case "device_missing": return sidText("ID зарегистрирован, устройство не добавлено", "ID registered, device not enrolled")
        case "device_active": return sidText("ID и устройство подтверждены", "ID and device verified")
        case "device_blocked": return sidText("Устройство отозвано или имеет другую роль", "Device revoked or wrong role")
        default: return sidText("Состояние недоступно", "Status unavailable")
        }
    }
    private func reset() {
        generation = UUID(); task?.cancel(); task = nil; authContext?.invalidate(); authContext = nil; busy = false; status = nil; notice = nil; pending = false; submissionEnabled = false; revokeTarget = nil; confirmRevoke = false; requestedName = ""
    }
    private struct Pending: Codable {
        let stage: String; let until: UInt64; let target: String?
        func waiting(_ state: SpyderAccountNetwork.Status) -> Bool {
            guard state.height <= until else { return false }
            if let target { return state.devices?.first(where: { $0.key == target })?.revoked_at == nil }
            return stage == state.stage && !(stage == "device_active" && state.active_name != nil)
        }
    }
    private func start(write: Bool, target: String? = nil) {
        guard !busy, phase == .active, let ticket = wallet.identityTicket, ticket.identityID == identity else { return }
        let token = UUID(); generation = token; busy = true; notice = nil; status = nil
        let nameInput = requestedName
        task = Task { @MainActor in
            let current: () -> Bool = { generation == token && !Task.isCancelled && wallet.isCurrentIdentity(ticket, active: phase != .background) }
            defer { if generation == token { authContext?.invalidate(); authContext = nil; busy = false; task = nil } }
            do {
                let network = try SpyderAccountNetwork()
                submissionEnabled = network.canSubmit
                let key = "spyder.identity.pending.v1.\(network.genesis).\(identity).\(device)"
                var state = try await network.status(identity: identity, device: device, controller: nil, name: nil, stillCurrent: current)
                guard current() else { return }
                status = state
                if UserDefaults.standard.object(forKey: key) != nil {
                    // Fail closed on malformed metadata: never treat corruption as
                    // permission to resend a possibly accepted operation.
                    guard let data = UserDefaults.standard.data(forKey: key), data.count <= 4096,
                          let previous = try? JSONDecoder().decode(Pending.self, from: data),
                          ["unregistered", "device_missing", "device_active"].contains(previous.stage),
                          previous.until > 0, previous.target == nil || SpyderIdentityProfilePolicy.validIdentity(previous.target ?? "") else {
                        pending = true
                        notice = sidText("Локальная запись ожидающей операции повреждена. Повторная отправка заблокирована.", "Pending operation metadata is damaged. Resubmission is blocked.", "Kutilayotgan operatsiya yozuvi shikastlangan. Qayta yuborish bloklandi.")
                        return
                    }
                    if previous.waiting(state) {
                        pending = true; notice = sidText("Операция ожидает финализации или окончания срока действия. Проверьте сеть позже.", "Operation awaits finality or expiry. Check network again.", "Operatsiya yakunlanishi yoki muddati tugashi kutilmoqda. Tarmoqni keyinroq tekshiring."); return
                    }
                }
                pending = false; UserDefaults.standard.removeObject(forKey: key)
                guard write else {
                    if !network.canSubmit { notice = sidText("Отправка операций в этой сборке не настроена.", "Operation submission is not configured in this build.") }
                    return
                }
                guard network.canSubmit, state.stage != "device_blocked" else { return }
                if let target {
                    guard state.stage == "device_active", target != device, state.devices?.contains(where: { $0.key == target && $0.role == "wallet" && $0.revoked_at == nil }) == true else { return }
                } else if state.stage == "device_active" && state.active_name != nil { return }
                let label = target == nil && state.stage == "device_active" ? try IdentityNetworkOperation.label(nameInput) : nil
                // WalletVault invalidates the context passed to revealForSigning.
                // Never reuse that context for device-credential authentication.
                let controller: String? = try {
                    guard state.stage == "unregistered" else { return nil }
                    let rootContext = LAContext(); authContext = rootContext
                    defer { rootContext.invalidate(); if generation == token { authContext = nil } }
                    let words = try WalletVault.revealForSigning(id: ticket.rootAccountID, reason: "Spyder ID", context: rootContext)
                    guard current() else { throw CancellationError() }
                    return try PersonalIdentityStore.networkController(phrase: words.joined(separator: " "))
                }()
                let initialStage = state.stage
                state = try await network.status(identity: identity, device: device, controller: controller, name: label, revokeDevice: target, stillCurrent: current)
                guard current() else { return }
                status = state
                guard state.stage == initialStage else { notice = sidText("Состояние изменилось. Проверьте новый этап.", "State changed. Review the next step."); return }
                guard let payload = state.payload else { notice = sidText("Имя недоступно или операция не разрешена на проверенной высоте.", "Name unavailable or operation not allowed at the verified height."); return }
                let context = LAContext(); authContext = context
                defer { context.invalidate(); if generation == token { authContext = nil } }
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: target == nil ? sidText("Подтвердите бесплатную регистрацию Spyder ID", "Approve free Spyder ID registration") : sidText("Подтвердите отзыв устройства", "Approve device revocation")), current() else { return }
                let signed: Data = try {
                    let rootContext = LAContext(); authContext = rootContext
                    defer { rootContext.invalidate(); if generation == token { authContext = context } }
                    let words = try WalletVault.revealForSigning(id: ticket.rootAccountID, reason: "Spyder ID", context: rootContext)
                    guard current() else { throw CancellationError() }
                    return try PersonalIdentityStore.signNetworkSetup(phrase: words.joined(separator: " "), payload: payload, expectedGenesis: network.genesis, expectedIdentity: identity, expectedDevice: device, expectedName: label, height: state.height, context: context, expectedRevocation: target)
                }()
                guard current() else { return }
                // Record only public operation metadata BEFORE POST. An ambiguous
                // network failure is never automatically retried.
                UserDefaults.standard.set(try JSONEncoder().encode(Pending(stage: state.stage, until: payload.valid_until, target: target)), forKey: key)
                pending = true
                try await network.submit(signed, stillCurrent: current)
                guard current() else { return }
                notice = sidText("Операция отправлена, но ещё не подтверждена. Проверьте сеть.", "Operation submitted, not yet finalized. Check network.")
            } catch {
                guard current() else { return }
                status = nil
                notice = sidText("Не удалось подтвердить состояние сети. Локальный аккаунт и данные сохранены. Повторите проверку.", "Could not verify network state. Local account and data are preserved. Check again.")
            }
        }
    }
}
#endif
