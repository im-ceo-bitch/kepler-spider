#if SPYDER_MESSENGER_V2
import SwiftUI
import LocalAuthentication

extension SpyderCaseReceipt {
    var localizedState: String {
        switch state {
        case "received": return sidText("Обращение принято", "Request received", "Murojaat qabul qilindi")
        case "reviewing" where kind == "delete" && SpyderOperator.immediate:
            return sidText("Удаление пока не подтверждено", "Deletion not yet confirmed", "O‘chirish hali tasdiqlanmadi")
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
                if let url = SpiderLegalDocument.supportAddress {
                    Link(destination: url) {
                        Label(sidText("Связаться с поддержкой", "Contact support", "Yordamga murojaat qilish"),
                              systemImage: "arrow.up.right.square").frame(minHeight: 44)
                    }.accessibilityIdentifier("support.contact")
                    if url.host == "messenger.spyder.ac" {
                        Text(sidText("Оператор сайта — Азиз Кадыров, Узбекистан.",
                                     "The site is operated by Aziz Kadyrov, Uzbekistan.",
                                     "Sayt operatori — Aziz Qodirov, O‘zbekiston."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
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
                ForEach([SpiderLegalDocument.terms, .privacy]) { document in
                    NavigationLink { SpiderLegalView(document: document) } label: {
                        Text(document.title)
                    }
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
    @State private var submittingDeletion = false
    @State private var needsSupport = false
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
            if deletion, latest?.receipt?.state != "deleted" { consequences }
            if !SpyderCaseService.configured || (deletion && SpyderOperator.deadline == nil) {
                Section {
                    Text(sidText("Служба обращений в этой сборке не подключена. Запрос не отправлен.",
                                 "This build has no request service connected. No request has been sent.",
                                 "Bu versiyada murojaatlar xizmati ulanmagan. So‘rov yuborilmadi."))
                    help
                }
            } else if let owner, current {
                if deletion {
                    if let latest { row(latest) }
                    if latest?.receipt?.state != "deleted" { controls(owner) }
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
                    if job != nil {
                        if submittingDeletion {
                            Text(sidText("Подтверждаем удаление аккаунта", "Confirming account deletion", "Akkauntni o‘chirish tasdiqlanmoqda"))
                                .font(.headline).accessibilityAddTraits(.isHeader)
                        }
                        ProgressView(submittingDeletion
                            ? sidText("Ждём ответ сервиса…", "Waiting for the service…", "Xizmat javobi kutilmoqda…")
                            : sidText("Проверяем статус…", "Checking status…", "Holat tekshirilmoqda…"))
                            .accessibilityIdentifier("account.request.progress")
                    } else if let notice {
                        Text(notice).font(.subheadline).accessibilityFocused($focus)
                        HStack(spacing: 24) {
                            if needsSupport { help }
                            Button(sidText("Закрыть", "Close", "Yopish")) { self.notice = nil }.frame(minHeight: 44)
                        }
                    }
                }.padding(.horizontal, WalletTheme.pageInset).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading).background(WalletTheme.canvas)
            }
        }
        .navigationTitle(Self.title(deletion)).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(SpyderOperator.immediate
            ? sidText("Удалить аккаунт сейчас?", "Delete account now?", "Akkaunt hozir o‘chirilsinmi?")
            : sidText("Запросить удаление аккаунта?", "Request account deletion?", "Akkauntni o‘chirish so‘ralsinmi?"),
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible, presenting: confirmation) { ticket in
                Button(Self.title(true), role: .destructive) {
                    guard owner == ticket, current else { return }
                    run(ticket, submit: true)
                }.accessibilityIdentifier("account.delete.confirm")
                Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
            } message: { ticket in
                Text(confirmationMessage(ticket))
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

    private var help: some View {
        NavigationLink { SpyderSupportView() } label: {
            Text(sidText("Помощь", "Help", "Yordam")).frame(minHeight: 44)
        }.accessibilityIdentifier("account.request.help")
    }

    private func confirmationMessage(_ ticket: SpyderIdentitySessionTicket) -> String {
        let id = String(ticket.identityID.prefix(8)) + "…" + String(ticket.identityID.suffix(8))
        if SpyderOperator.immediate {
            return sidText("После проверки владельца сервис сразу начнёт удаление аккаунта \(id). Это действие нельзя отменить.",
                           "Once you authenticate, the service starts deleting account \(id) immediately. This cannot be undone.",
                           "Egasi tasdiqlagach, xizmat \(id) akkauntini darhol o‘chira boshlaydi. Buni bekor qilib bo‘lmaydi.")
        }
        return sidText("После проверки владельца отправим запрос для аккаунта \(id). Удалённые данные вернуть нельзя.",
                       "After authentication, we’ll request deletion of account \(id). Erased data cannot be restored.",
                       "Tasdiqlashdan keyin \(id) akkauntini o‘chirish so‘rovi yuboriladi. O‘chirilgan ma’lumotlarni tiklab bo‘lmaydi.")
    }

    private var consequences: some View {
        Section {
            if SpyderOperator.immediate {
                Text(sidText("После подтверждения сервис сразу начнёт удаление аккаунта, сеансов, подписки на уведомления и данных на серверах оператора. Восстановить аккаунт нельзя.",
                             "Once you confirm, the service immediately starts deleting your account, sessions, notification subscription and data on the operator’s servers. The account cannot be restored.",
                             "Tasdiqlaganingizdan so‘ng xizmat akkaunt, seanslar, bildirishnoma obunasi va operator serverlaridagi ma’lumotlarni darhol o‘chira boshlaydi. Akkauntni tiklab bo‘lmaydi."))
                Text(sidText("Сервис оставит защитную метку, чтобы этот аккаунт нельзя было восстановить. Жалобы других пользователей могут сохраниться.",
                             "The service retains a tag to prevent account restoration. Reports filed by other users may remain.",
                             "Xizmat akkaunt qayta tiklanmasligi uchun himoya belgisini saqlaydi. Boshqa foydalanuvchilarning shikoyatlari saqlanishi mumkin."))
            } else if let days = SpyderOperator.deadline, days > 0 {
                let unit = days % 10 == 1 && days != 11 ? "дня" : "дней"
                Text(sidText("Пилотная служба рассмотрит запрос на удаление аккаунта и связанных данных на серверах. Обработка займёт до \(days) \(unit).",
                             "The pilot service reviews requests to delete your account and associated server data. Allow up to \(days) \(days == 1 ? "day" : "days").",
                             "Sinov xizmati akkaunt va serverdagi tegishli ma’lumotlarni o‘chirish so‘rovini ko‘rib chiqadi. Ko‘rib chiqish muddati — \(days) kun."))
            }
            Text(sidText("Ключи, история чатов, файлы и Spider Pass останутся на этом устройстве. Копии у собеседников и история публичного реестра, включая имя .spyder, не удалятся.",
                         "Keys, chat history, files and Spider Pass stay on this device. Recipients’ copies and public registry history, including .spyder name records, are unaffected.",
                         "Kalitlar, chat tarixi, fayllar va Spider Pass shu qurilmada qoladi. Suhbatdoshlardagi nusxalar va ochiq reyestr tarixi, jumladan .spyder nomi yozuvlari o‘chirilmaydi."))
        } header: { Text(sidText("Что произойдёт", "What happens", "Nima bo‘ladi")) }
    }

    private func controls(_ ticket: SpyderIdentitySessionTicket) -> some View {
        Section {
            if SpyderDeletionPolicy.canSubmit(latest, immediate: SpyderOperator.immediate) {
                DisclosureGroup(sidText("Какие данные уйдут", "What is sent", "Nima yuboriladi")) {
                    if let host = SpyderCaseService.host { Text(verbatim: host) }
                    Text(verbatim: ticket.identityID).font(.footnote.monospaced())
                    Text(sidText("Оператор получит этот публичный ID, номер запроса, время и подпись. Секретные ключи остаются на устройстве.",
                                 "The operator receives this public ID, request number, time and signature. Secret keys stay on the device.",
                                 "Operator ushbu ochiq ID, so‘rov raqami, vaqt va imzoni oladi. Maxfiy kalitlar qurilmada qoladi."))
                }
                Button(role: .destructive) { confirmation = ticket } label: {
                    Text(latest != nil && latest?.receipt?.closed != true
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
        submittingDeletion = false
        needsSupport = false
    }

    private func run(_ ticket: SpyderIdentitySessionTicket, submit: Bool = false, entry: SpyderCaseLedger.Entry? = nil) {
        guard job == nil, current, owner == ticket else { return }
        let attempt = generation
        let allowed: @MainActor () -> Bool = { current && owner == ticket && generation == attempt }
        notice = nil
        submittingDeletion = submit
        needsSupport = false
        job = Task { @MainActor in
            defer {
                if generation == attempt {
                    job = nil
                    submittingDeletion = false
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
                } else if case SpyderCaseError.unavailable = error {
                    needsSupport = true
                    notice = sidText("Служба недоступна. Подтверждения нет. Обнови статус или открой «Помощь».",
                                     "Service unavailable. No confirmation received. Refresh the status or open Help.",
                                     "Xizmat ishlamayapti. Tasdiq kelmadi. Holatni yangilang yoki Yordamni oching.")
                } else if case SpyderCaseError.busy = error {
                    notice = sidText("Сервис занят. Повтори запрос чуть позже.", "The service is busy. Please retry shortly.", "Xizmat band. Birozdan so‘ng qayta urining.")
                } else if case SpyderCaseError.missing = error {
                    notice = sidText("Запрос не найден или срок хранения истёк.", "No request found or the retention period expired.", "So‘rov topilmadi yoki saqlash muddati tugadi.")
                } else if case SpyderCaseError.conflict = error {
                    notice = sidText("Возможно, уже есть запрос. Нажми «Найти последний запрос».", "A request may already exist. Tap Find latest request.", "So‘rov mavjud bo‘lishi mumkin. Oxirgi so‘rovni topishni tanlang.")
                } else {
                    needsSupport = true
                    notice = sidText("Нет подтверждения. Проверь подключение и обнови статус.", "No confirmation. Check your connection and refresh the status.", "Tasdiq yo‘q. Ulanishni tekshirib, holatni yangilang.")
                }
            }
        }
    }
}
#endif
