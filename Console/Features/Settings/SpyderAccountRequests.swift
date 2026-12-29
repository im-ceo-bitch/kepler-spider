#if SPYDER_MESSENGER_V2
import SwiftUI
import LocalAuthentication

extension SpyderCaseReceipt {
    var localizedState: String {
        switch state {
        case "received": return sidText("Обращение принято", "Request received", "Murojaat qabul qilindi")
        case "reviewing": return sidText("На рассмотрении", "Under review", "Ko‘rib chiqilmoqda")
        case "declined": return sidText("Отклонено", "Declined", "Rad etildi")
        case "resolved": return sidText("Жалоба рассмотрена", "Report reviewed", "Shikoyat ko‘rib chiqildi")
        case "deleted": return sidText("Сервис подтвердил удаление", "Service confirmed deletion", "Xizmat o‘chirishni tasdiqladi")
        default: return sidText("Статус неизвестен", "Unknown status", "Holat noma’lum")
        }
    }
}

@MainActor struct SpyderSupportView: View {
    var body: some View {
        List {
            Section {
                if let url = SpyderOperator.link("SpyderSupportURL") {
                    Link(destination: url) {
                        Label(sidText("Связаться с поддержкой", "Contact support", "Yordamga murojaat qilish"),
                              systemImage: "arrow.up.right.square")
                    }.accessibilityIdentifier("support.contact")
                } else {
                    Text(sidText("Участникам теста доступна связь с разработчиком в TestFlight. Открой Spider Messenger в TestFlight и выбери отправку отзыва.",
                                 "For this pilot, open Spider Messenger in TestFlight and select Send Beta Feedback to contact the developer.",
                                 "Sinov bo‘yicha dasturchiga yozish uchun TestFlight’da Spider Messenger’ni ochib, fikr yuborishni tanlang."))
                }
            } footer: {
                Text(sidText("Не отправляй пароли, 24 слова, ключи или снимки личных сообщений.",
                             "Never send passwords, your 24 words, keys or screenshots of private messages.",
                             "Parollar, 24 ta so‘z, kalitlar yoki shaxsiy xabarlar skrinshotlarini yubormang."))
            }
            Section {
                Text(sidText("В запросе на переписку или профиле собеседника выбери «Пожаловаться». Блокировка на этом устройстве действует отдельно.",
                             "Choose Report in a message request or the person's profile. Blocking on this device is a separate action.",
                             "Xabar so‘rovida yoki suhbatdosh profilida shikoyat qilishni tanlang. Ushbu qurilmada bloklash alohida amal."))
                if SpyderCaseService.configured {
                    NavigationLink { SpyderAccountRequests(deletion: false) } label: { Text(SpyderAccountRequests.title(false)) }
                }
            } header: { Text(sidText("Нежелательные сообщения", "Unwanted messages", "Keraksiz xabarlar")) }
            Section {
                NavigationLink { SpyderStorageStatusView() } label: {
                    Text(sidText("Хранение и восстановление", "Storage and recovery", "Saqlash va tiklash"))
                }
                NavigationLink { SpiderLegalView(document: .privacy) } label: {
                    Text(SpiderLegalDocument.privacy.title)
                }
            }
        }.navigationTitle(sidText("Помощь", "Help", "Yordam")).navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor struct SpyderAccountRequests: View {
    let deletion: Bool
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var entries: [SpyderCaseLedger.Entry] = []
    @State private var owner: SpyderIdentitySessionTicket?
    @State private var job: Task<Void, Never>?
    @State private var notice: String?
    @State private var confirmation: SpyderIdentitySessionTicket?
    @State private var captured = UIScreen.main.isCaptured
    @State private var generation = UUID()
    @AccessibilityFocusState private var focus: Bool

    static func title(_ deleting: Bool) -> String {
        deleting ? sidText("Удалить аккаунт", "Delete account", "Akkauntni o‘chirish")
                 : sidText("Мои обращения", "My requests", "Murojaatlarim")
    }

    private var current: Bool {
        guard let owner, !captured else { return false }
        return access.isCurrentIdentity(owner, active: phase == .active)
    }

    private var latest: SpyderCaseLedger.Entry? {
        entries.first(where: { $0.kind == "delete" })
    }

    var body: some View {
        List {
            if deletion { consequences }
            if !SpyderCaseService.configured || (deletion && SpyderOperator.deadline == nil) {
                Section {
                    Text(sidText("К этой тестовой сборке не подключена служба удаления аккаунта. Запрос не отправлен.",
                                 "This test build has no account deletion service configured. No request has been sent.",
                                 "Sinov versiyasida akkauntni o‘chirish xizmati ulanmagan. So‘rov yuborilmadi."))
                    NavigationLink { SpyderSupportView() } label: { Text(sidText("Помощь", "Help", "Yordam")) }
                }
            } else if let owner, current {
                if deletion {
                    if let latest { row(latest) }
                    controls(owner)
                } else if entries.isEmpty {
                    Text(sidText("Здесь появятся жалобы и запросы на удаление, отправленные сервису с этого устройства.",
                                 "Reports and deletion requests sent to the service from this device will appear here.",
                                 "Bu qurilmadan xizmatga yuborilgan shikoyat va o‘chirish so‘rovlari shu yerda ko‘rinadi."))
                } else {
                    ForEach(entries) { entry in row(entry) }
                }
                Section {
                    if let host = SpyderCaseService.host { Text(verbatim: host) }
                    Text(sidText("При проверке статуса сервис получает публичный ID, сертификат устройства, подпись, время и номер обращения. Результат доступен 30 дней после закрытия.",
                                 "Checking sends your public ID, device certificate, signature, time and request number. Results are available for 30 days after closure.",
                                 "Tekshirishda ochiq ID, qurilma sertifikati, imzo, vaqt va murojaat raqami yuboriladi. Natija yopilgandan keyin 30 kun saqlanadi."))
                }.font(.footnote).foregroundStyle(WalletTheme.secondary)
            } else if phase == .active && !captured {
                Section {
                    Text(sidText("Не удалось открыть обращения для этого ID.", "Could not open requests for this ID.", "Bu ID murojaatlarini ochib bo‘lmadi."))
                    Button(sidText("Повторить", "Retry", "Qayta urinish")) { load() }
                }
            }
        }
        .disabled(job != nil)
        .safeAreaInset(edge: .bottom) {
            if job != nil || notice != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if job != nil { ProgressView(sidText("Проверяем…", "Checking…", "Tekshirilmoqda…")) }
                    else if let notice {
                        Text(notice).font(.subheadline).accessibilityFocused($focus)
                        Button(sidText("Закрыть", "Close", "Yopish")) { self.notice = nil }.frame(minHeight: 44)
                    }
                }.padding(.horizontal, WalletTheme.pageInset).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading).background(WalletTheme.canvas)
            }
        }
        .navigationTitle(Self.title(deletion)).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(sidText("Запросить удаление аккаунта?", "Request account deletion?", "Akkauntni o‘chirish so‘ralsinmi?"),
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation) { ticket in
                Button(Self.title(true), role: .destructive) {
                    guard owner == ticket, current else { return }
                    run(ticket, submit: true)
                }.accessibilityIdentifier("account.delete.confirm")
                Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
            } message: { _ in
                Text(sidText("После подтверждения владельца запрос будет подписан и отправлен. Удалённые сервисом данные вернуть нельзя.",
                             "After owner authentication, the request will be signed and sent. Data erased by the service cannot be restored.",
                             "Egasi tasdiqlagach, so‘rov imzolanadi va yuboriladi. Xizmat o‘chirgan ma’lumotlar tiklanmaydi."))
            }
        .privacySensitive().modifier(SIDPrivacyShield())
        .accessibilityHidden(phase != .active || captured)
        .overlay { if phase != .active || captured { WalletTheme.canvas.ignoresSafeArea() } }
        .onAppear { load() }
        .onDisappear { reset() }
        .onChange(of: access.identitySessionEpoch) { _, _ in reset(); load() }
        .onChange(of: access.unlocked) { _, unlocked in reset(); if unlocked { load() } }
        .onChange(of: phase) { _, value in
            if value == .background { reset() }
            else if value == .active && job == nil { load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = UIScreen.main.isCaptured
            reset()
            if !captured { load() }
        }
    }

    private var consequences: some View {
        Section {
            Text(sidText("Сервису будет отправлен запрос на полное удаление аккаунта, связанных с ним данных и размещённых у оператора материалов.",
                         "This requests permanent deletion of your service account, associated data and content held by the operator.",
                         "Xizmatga akkaunt, unga bog‘liq ma’lumotlar va operatorda saqlanadigan kontentni butunlay o‘chirish so‘rovi yuboriladi."))
            Text(sidText("Ключи, история на этом iPhone, файлы и Spider Pass останутся на устройстве. Сохрани резервные копии до удаления приложения.",
                         "Local keys, chat history, files and Spider Pass remain on this iPhone. Back up your data before removing the app.",
                         "Kalitlar, tarix, fayllar va Spider Pass ushbu iPhone’da qoladi. Ilovani o‘chirishdan oldin zaxira nusxa yarating."))
            Text(sidText("У собеседников могут остаться копии сообщений. Публичные записи реестра, включая историю имени .spyder, могут сохраниться.",
                         "Recipients may keep copies of messages. Public registry records, including .spyder name history, may remain.",
                         "Suhbatdoshlarda xabarlar nusxalari qolishi mumkin. Ochiq reyestr yozuvlari, jumladan .spyder nomi tarixi saqlanishi mumkin."))
            if SpyderCaseService.configured, let days = SpyderOperator.deadline {
                let unit = days % 10 == 1 && days != 11 ? "дня" : "дней"
                Text(sidText("Обработка займёт до \(days) \(unit). Проверь результат здесь или в разделе «Мои обращения».",
                             "Allow up to \(days) \(days == 1 ? "day" : "days"). Check here or in My requests.",
                             "Ko‘rib chiqish muddati — \(days) kun. Natijani shu yerda yoki Murojaatlarim bo‘limida tekshiring."))
            }
        } header: { Text(sidText("Что произойдёт", "What happens", "Nima bo‘ladi")) }
    }

    private func controls(_ ticket: SpyderIdentitySessionTicket) -> some View {
        Section {
            if latest == nil || latest?.receipt == nil || latest?.receipt?.state == "declined" {
                DisclosureGroup(sidText("Какие данные уйдут", "What is sent", "Nima yuboriladi")) {
                    if let host = SpyderCaseService.host { Text(verbatim: host) }
                    Text(verbatim: ticket.identityID).font(.footnote.monospaced())
                    Text(sidText("Оператор получит этот публичный ID, номер запроса, время и подпись. Секретные ключи остаются на устройстве.",
                                 "The operator receives this public ID, request number, time and signature. Secret keys stay on the device.",
                                 "Operator ushbu ochiq ID, so‘rov raqami, vaqt va imzoni oladi. Maxfiy kalitlar qurilmada qoladi."))
                }
                Button(role: .destructive) { confirmation = ticket } label: {
                    Text(latest != nil && latest?.receipt == nil
                         ? sidText("Повторить тот же запрос", "Retry the same request", "Shu so‘rovni qaytarish")
                         : Self.title(true)).frame(minHeight: 44)
                }.accessibilityIdentifier("account.delete.submit")
            }
            Button(sidText("Найти последний запрос", "Find latest request", "Oxirgi so‘rovni topish")) { run(ticket) }
                .frame(minHeight: 44).accessibilityIdentifier("account.delete.find")
        }
    }

    private func row(_ entry: SpyderCaseLedger.Entry) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(entry.receipt?.localizedState ?? sidText("Приём не подтверждён", "Receipt unconfirmed", "Qabul tasdiqlanmadi"))
                    .font(.headline)
                Text(Date(timeIntervalSince1970: Double(entry.receipt?.updated ?? entry.created)), format: .dateTime.day().month().year().hour().minute())
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                Text(verbatim: entry.id).font(.footnote.monospaced()).textSelection(.enabled)
            }
            if let owner, entry.receipt?.closed != true {
                Button(sidText("Обновить статус", "Refresh status", "Holatni yangilash")) { run(owner, entry: entry) }
                    .frame(minHeight: 44).accessibilityIdentifier("account.request.refresh")
            }
        } header: {
            Text(entry.kind == "delete" ? sidText("Удаление аккаунта", "Account deletion", "Akkauntni o‘chirish")
                                        : sidText("Жалоба", "Report", "Shikoyat"))
        }
    }

    private func load() {
        guard phase == .active, !captured, let ticket = access.identityTicket,
              let rows = try? SpyderCaseService.history(ticket).entries else { owner = nil; entries = []; return }
        owner = ticket
        entries = rows
    }

    private func reset() {
        generation = UUID()
        job?.cancel()
        job = nil
        entries = []
        owner = nil
        confirmation = nil
        notice = nil
    }

    private func run(_ ticket: SpyderIdentitySessionTicket, submit: Bool = false, entry: SpyderCaseLedger.Entry? = nil) {
        guard job == nil, current, owner == ticket else { return }
        let attempt = generation
        let allowed: @MainActor () -> Bool = { current && owner == ticket && generation == attempt }
        notice = nil
        job = Task { @MainActor in
            defer {
                if generation == attempt {
                    job = nil
                    load()
                    focus = true
                }
            }
            do {
                let reply: SpyderCaseReceipt
                if submit {
                    reply = try await SpyderCaseService.delete(ticket: ticket, access: access, active: allowed)
                } else {
                    reply = try await SpyderCaseService.status(entry, ticket: ticket, access: access, active: allowed)
                }
                guard allowed() else { return }
                notice = reply.localizedState
            } catch {
                guard !Task.isCancelled, generation == attempt, access.identityTicket == ticket else { return }
                if error is LAError || error is CancellationError {
                    notice = sidText("Подтверждение прервано. Проверь статус перед повтором.", "Confirmation interrupted. Check the status before retrying.", "Tasdiqlash to‘xtadi. Takrorlashdan oldin holatni tekshiring.")
                } else if case SpyderCaseError.missing = error {
                    notice = sidText("Запрос не найден или срок хранения истёк.", "No request found or the retention period expired.", "So‘rov topilmadi yoki saqlash muddati tugadi.")
                } else if case SpyderCaseError.conflict = error {
                    notice = sidText("Возможно, уже есть запрос. Нажми «Найти последний запрос».", "A request may already exist. Tap Find latest request.", "So‘rov mavjud bo‘lishi mumkin. Oxirgi so‘rovni topishni tanlang.")
                } else {
                    notice = sidText("Нет подтверждения. Проверь подключение и обнови статус.", "No confirmation. Check your connection and refresh the status.", "Tasdiq yo‘q. Ulanishni tekshirib, holatni yangilang.")
                }
            }
        }
    }
}
#endif
