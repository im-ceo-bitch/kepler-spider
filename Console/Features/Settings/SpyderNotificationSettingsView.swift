import SwiftUI
import UserNotifications
import UniformTypeIdentifiers

@MainActor struct SpyderNotificationSettingsView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @AppStorage("spyder.chat.sound.sent.enabled") private var sendingSound = true
    @State private var permission: UNAuthorizationStatus?
    @State private var changing = false
    @State private var checking = false
    @State private var forget = false
    @State private var picking = false
    @State private var selecting: Selection?
    @State private var confirmation: PendingPlan?
    @State private var importTask: Task<Void, Never>?
    @State private var result: String?
    @State private var busy = false
    @State private var committing = false
    @State private var hasAuthority = false

    private struct Selection: Equatable {
        let ticket: SpyderIdentitySessionTicket
        let mailbox: Bool
        let id = UUID()
    }
    private struct PendingPlan: Identifiable {
        let selection: Selection
        let signed: SpyderMailboxProvisioning
        let name: String
        var id: UUID { selection.id }
    }
    private var canSwitch: Bool {
        if chat.pushEnabled { return true }
        guard access.identityTicket?.identityID == chat.notificationOwner, chat.notificationOwner != nil else { return false }
        switch chat.subscriptionState {
        case .disabled: return true
        default: return false
        }
    }
    private var permissionText: String {
        switch permission {
        case .authorized: return sidText("Разрешены", "Allowed", "Ruxsat berilgan")
        case .provisional: return sidText("Тихие", "Quiet", "Ovozsiz")
        case .ephemeral: return sidText("Временно", "Temporary", "Vaqtinchalik")
        case .denied: return sidText("Запрещены", "Denied", "Rad etilgan")
        case .notDetermined: return sidText("Не запрашивались", "Not requested", "So‘ralmagan")
        default: return sidText("Проверяем…", "Checking…", "Tekshirilmoqda…")
        }
    }

    var body: some View {
        List {
            preference
            if chat.hasPushGateway || chat.pushEnabled { connection }
            Section {
                Toggle(sidText("Звук отправки", "Sent message sound", "Yuborish ovozi"), isOn: $sendingSound)
                Button {
                    SpyderSonicPlayer.shared.preview("spyder_sent")
                } label: {
                    Label(sidText("Прослушать", "Preview sound", "Tinglash"), systemImage: "play.circle")
                        .frame(minHeight: 44)
                }
            } header: { Text(sidText("Звуки", "Sounds", "Tovushlar")) }
            if hasAuthority {
                Section {
                    Button { choose(mailbox: true) } label: {
                        Label(sidText("Подключить доставку для чата", "Set up chat delivery", "Chat uchun yetkazishni sozlash"),
                              systemImage: "tray.and.arrow.down").frame(minHeight: 44)
                    }.disabled(!chat.isCandidateReady(for: access.identityTicket) || busy)
                        .accessibilityIdentifier("delivery.plan")
                } footer: {
                    Text(sidText("Для настроенной сети нужен подписанный файл оператора. Сообщения хранятся на узле в зашифрованном виде.",
                                 "A signed file from your network operator is required. The node stores encrypted messages.",
                                 "Tarmoq operatori imzolagan fayl kerak. Xabarlar tugunda shifrlangan holda saqlanadi."))
                }
            }
            if busy {
                HStack {
                    ProgressView()
                    if committing {
                        Text(sidText("Сохраняем маршрут…", "Saving route…", "Yo‘nalish saqlanmoqda…"))
                    } else {
                        Text(sidText("Проверяем файл…", "Checking file…", "Fayl tekshirilmoqda…"))
                        Spacer()
                        Button(sidText("Отмена", "Cancel", "Bekor qilish"), action: clearImport).frame(minHeight: 44)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationBarBackButtonHidden(committing)
        .navigationTitle(sidText("Уведомления и звуки", "Notifications and sounds", "Bildirishnomalar va tovushlar"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: phase == .active) {
            guard phase == .active else { return }
            hasAuthority = SpyderMailboxProvisioning.authority() != nil
            await reload()
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { outcome in
            guard let current = selecting else { return }
            switch outcome {
            case .success(let url): read(url, selection: current)
            case .failure: clearImport(); result = invalidFile
            }
        }
        .alert(item: $confirmation) { plan in
            Alert(title: Text(sidText("Подключить доставку?", "Set up delivery?", "Yetkazish sozlansinmi?")),
                  message: Text(verbatim: plan.name + "\n" + sidText("Новый маршрут заменит предыдущий для этого чата.", "This replaces any existing route for the chat.", "Bu chatning avvalgi yo‘nalishi almashtiriladi.")),
                  primaryButton: .default(Text(sidText("Подключить", "Connect", "Ulash"))) { apply(plan) },
                  secondaryButton: .cancel { clearImport() })
        }
        .alert(sidText("Доставка", "Delivery", "Yetkazish"), isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button(sidText("Закрыть", "Close", "Yopish")) { result = nil }
        } message: { Text(verbatim: result ?? "") }
        .onChange(of: access.identitySessionEpoch) { _, _ in clearImport(); result = nil }
        .onChange(of: phase) { _, next in if next == .background { clearImport(); result = nil } }
        .onDisappear { clearImport() }
    }

    private var preference: some View {
        Section {
            if canSwitch || chat.pushEnabled {
                Toggle(sidText("Уведомления о сообщениях", "Message notifications", "Xabar bildirishnomalari"),
                       isOn: Binding(get: { chat.pushEnabled }, set: { change($0) }))
                    .disabled(changing || busy).accessibilityIdentifier("delivery.notifications")
            }
            if chat.subscriptionState == .setup && chat.hasPushGateway && !chat.pushEnabled {
                Button { choose(mailbox: false) } label: {
                    Label(sidText("Подключить уведомления", "Set up notifications", "Bildirishnomalarni sozlash"), systemImage: "bell")
                        .frame(minHeight: 44)
                }.disabled(busy || chat.notificationOwner == nil).accessibilityIdentifier("delivery.grant")
            }
            if permission == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button(sidText("Открыть настройки iPhone", "Open iPhone Settings", "iPhone sozlamalarini ochish")) { openURL(url) }
                    .frame(minHeight: 44)
            }
            Text(status).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                .accessibilityIdentifier("delivery.status")
            if let message = chat.pushStatus { Text(verbatim: message).font(.footnote).foregroundStyle(WalletTheme.secondary) }
        } header: { Text(sidText("Сообщения", "Messages", "Xabarlar")) } footer: {
            if chat.hasPushGateway {
                Text(sidText("После включения сервис получит твой ID и токен устройства. Имя собеседника и текст сообщения не попадают в уведомление.",
                             "When enabled, the service receives your ID and device token. Notifications omit names and message text.",
                             "Yoqilganda xizmat ID va qurilma tokenini oladi. Bildirishnomada suhbatdosh ismi va xabar matni bo‘lmaydi."))
            }
        }
    }

    private var connection: some View {
        Section {
            DisclosureGroup(sidText("Подключение", "Connection", "Ulanish")) {
                LabeledContent(sidText("Разрешение iOS", "iOS permission", "iOS ruxsati"), value: permissionText)
                LabeledContent(sidText("Токен APNs", "APNs token", "APNs tokeni"),
                               value: chat.candidateAPNsTokenReady ? sidText("Получен", "Received", "Olindi") : sidText("Не получен", "Not received", "Olinmadi"))
                if case .confirmed(let receipt) = chat.subscriptionState {
                    LabeledContent(sidText("Маршруты", "Routes", "Yo‘nalishlar"), value: String(receipt.routes))
                    LabeledContent(sidText("Подписка до", "Valid until", "Amal qilish muddati")) {
                        Text(Date(timeIntervalSince1970: Double(receipt.expires_ms) / 1000), style: .date)
                    }
                }
                Button(checking ? sidText("Проверяем…", "Checking…", "Tekshirilmoqda…") : sidText("Проверить подключение", "Check connection", "Ulanishni tekshirish")) {
                    Task { await reload(force: true) }
                }.disabled(checking || changing).frame(minHeight: 44)
                if !chat.pushEnabled && (chat.subscriptionState == .disabled || chat.subscriptionState == .unrecognized || chat.subscriptionState == .differentBuild) {
                    Button(sidText("Удалить подключение", "Remove connection", "Ulanishni olib tashlash"), role: .destructive) {
                        forget = true
                    }.frame(minHeight: 44)
                    .confirmationDialog(sidText("Удалить настройки с устройства?", "Remove setup from this device?", "Sozlamalar qurilmadan olib tashlansinmi?"),
                                        isPresented: $forget, titleVisibility: .visible) {
                        Button(sidText("Удалить", "Remove", "Olib tashlash"), role: .destructive) {
                            guard let ticket = access.identityTicket else { return }
                            do { try chat.removePushGrant(for: ticket) } catch { result = invalidFile }
                        }
                    } message: {
                        Text(sidText("Для повторного подключения понадобится файл оператора. Если отзыв не подтверждён, обратись к оператору.",
                                     "Reconnecting requires the operator file. If removal was not confirmed, contact the operator.",
                                     "Qayta ulash uchun operator fayli kerak. Bekor qilish tasdiqlanmasa, operatorga murojaat qiling."))
                    }
                }
            }
        }
    }

    private var status: String {
        switch chat.subscriptionState {
        case .unconfigured:
            return sidText("В этой сборке уведомления не настроены. Проверять новые сообщения можно в чатах.", "This build has no notification service. Open Chats to check for messages.", "Bu versiyada bildirishnomalar sozlanmagan. Yangi xabarlarni chatlarda tekshiring.")
        case .setup:
            return sidText("Для первого подключения выбери личный файл от оператора сети.", "Select your private setup file from the network operator.", "Ulanish uchun tarmoq operatori bergan shaxsiy faylni tanlang.")
        case .disabled:
            return sidText("Уведомления выключены.", "Notifications are off.", "Bildirishnomalar o‘chirilgan.")
        case .waitingToken:
            return sidText("Ожидаем регистрацию в Apple.", "Waiting for Apple registration.", "Apple ro‘yxatidan o‘tish kutilmoqda.")
        case .connecting:
            return sidText("Подключаем уведомления…", "Connecting notifications…", "Bildirishnomalar ulanmoqda…")
        case .revoking:
            return sidText("Отменяем подписку…", "Removing subscription…", "Obuna bekor qilinmoqda…")
        case .confirmed(let receipt):
            if Date(timeIntervalSince1970: Double(receipt.expires_ms) / 1000) <= Date() {
                return sidText("Подписку нужно обновить.", "Subscription needs renewal.", "Obunani yangilash kerak.")
            }
            return sidText("Подписка подтверждена. Показ и звук зависят от настроек iOS.", "Subscription confirmed. Alerts and sounds depend on iOS Settings.", "Obuna tasdiqlandi. Ko‘rsatish va ovoz iOS sozlamalariga bog‘liq.")
        case .revokePending:
            return sidText("На устройстве отключено. Сервер ещё не подтвердил отмену. Повторим при подключении.", "Off on this device. The server has not confirmed removal. We’ll retry when connected.", "Qurilmada o‘chirildi. Server hali tasdiqlamadi. Ulanish tiklanganda qayta urinamiz.")
        case .unavailable:
            return sidText("Подписка пока не подтверждена. Повторим при подключении.", "Subscription unconfirmed. We’ll retry when connected.", "Obuna tasdiqlanmadi. Ulanish tiklanganda qayta urinamiz.")
        case .unrecognized, .denied:
            return sidText("Сервис не подтвердил доступ. Обратись к оператору сети за новым подключением.", "Access was not confirmed. Ask your operator for a new setup.", "Ruxsat tasdiqlanmadi. Yangi ulanish uchun operatorga murojaat qiling.")
        case .rejected:
            return sidText("Сервис отклонил регистрацию устройства. Проверь подключение повторно.", "Device registration was declined. Check the connection again.", "Qurilmani ro‘yxatga olish rad etildi. Ulanishni qayta tekshiring.")
        case .storage:
            return sidText("Не удалось проверить настройки на устройстве. Разблокируй iPhone и повтори попытку.", "Unable to check local settings. Unlock your iPhone and retry.", "Sozlamalar tekshirilmadi. iPhone qulfini ochib qayta urining.")
        case .differentBuild:
            return sidText("Сервис изменился. Для отзыва прежней подписки обратись к оператору.", "The service has changed. Contact your operator to revoke the old subscription.", "Xizmat o‘zgardi. Avvalgi obunani bekor qilish uchun operatorga murojaat qiling.")
        }
    }

    private var invalidFile: String {
        sidText("Не удалось применить настройки. Проверь файл, выбранный ID и срок действия.",
                "Could not apply setup. Check the file, selected ID and expiration.",
                "Sozlamalar qo‘llanmadi. Fayl, tanlangan ID va amal qilish muddatini tekshiring.")
    }
    private func change(_ enabled: Bool) {
        guard !changing, canSwitch, phase == .active, let ticket = access.identityTicket else { return }
        changing = true
        Task {
            defer { changing = false }
            guard access.isCurrentIdentity(ticket, active: phase == .active) else { return }
            if enabled { await chat.enablePush() } else { await chat.disablePush() }
            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }
    private func reload(force: Bool = false) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard !Task.isCancelled, phase == .active else { return }
        permission = settings.authorizationStatus
        await chat.resumeCandidatePushRegistration(force: force)
    }

    private func clearImport() {
        importTask?.cancel()
        importTask = nil
        selecting = nil
        confirmation = nil
        picking = false
        committing = false
        busy = false
    }
    private func choose(mailbox: Bool) {
        guard let ticket = access.identityTicket, phase == .active, access.unlocked, !busy else { return }
        selecting = Selection(ticket: ticket, mailbox: mailbox)
        picking = true
    }
    private func current(_ choice: Selection) -> Bool {
        choice == selecting && !Task.isCancelled && phase != .background &&
        access.isCurrentIdentity(choice.ticket, active: true)
    }
    private func read(_ url: URL, selection: Selection) {
        guard current(selection) else { return }
        busy = true
        importTask = Task { @MainActor in
            defer { if selecting == selection { busy = false; importTask = nil } }
            do {
                let bytes = try await SpyderDeliveryImport.read(url)
                guard current(selection) else { return }
                if selection.mailbox {
                    let plan = try SpyderMailboxProvisioning.verified(bytes, owner: selection.ticket.identityID)
                    guard chat.isCandidateReady(for: selection.ticket),
                          let peer = chat.contacts.first(where: { $0.id == plan.payload.peer }),
                          chat.nativeChatState[peer.id]?.privacy?.blocked == false else { throw SpyderPushFailure.invalid }
                    confirmation = PendingPlan(selection: selection, signed: plan, name: peer.username ?? peer.name)
                } else {
                    try chat.importPushGrant(bytes, for: selection.ticket)
                    result = sidText("Настройки сохранены. Теперь можно включить уведомления.", "Setup saved. You can now turn on notifications.", "Sozlamalar saqlandi. Endi bildirishnomalarni yoqishingiz mumkin.")
                }
            } catch { if current(selection) { result = invalidFile } }
        }
    }

    private func apply(_ plan: PendingPlan) {
        let choice = plan.selection
        guard current(choice), phase == .active, !busy else { return }
        committing = true
        busy = true
        importTask = Task { @MainActor in
            defer { if selecting == choice { busy = false; committing = false; importTask = nil } }
            do {
                let peer = plan.signed.payload.peer
                guard current(choice), phase == .active, chat.isCandidateReady(for: choice.ticket),
                      chat.nativeChatState[peer]?.privacy?.blocked == false,
                      let native = SpyderMessengerCandidateRegistry.provider as? SpyderNativeWalletBackend,
                      plan.signed.valid(owner: choice.ticket.identityID, now: Int64(Date().timeIntervalSince1970 * 1000)) else {
                    throw SpyderPushFailure.invalid
                }
                try await native.importMailboxPlan(plan.signed.payload.plan, for: peer)
                guard current(choice), chat.isCandidateReady(for: choice.ticket),
                      SpyderMessengerCandidateRegistry.provider === native else { return }
                result = sidText("Маршрут сохранён. Доставку подтвердит устройство получателя.", "Route saved. Delivery requires a receipt from the recipient’s device.", "Yo‘nalish saqlandi. Yetkazishni qabul qiluvchining qurilmasi tasdiqlaydi.")
                await chat.recoverConnection(for: choice.ticket)
            } catch { if current(choice) { result = invalidFile } }
        }
    }
}
