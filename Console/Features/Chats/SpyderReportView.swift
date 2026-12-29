import SwiftUI
import LocalAuthentication
import UIKit

/// Shared by unopened requests and existing chats. No message or attachment
/// enters this screen. Blocking remains available independently of the service.
@MainActor struct SpyderReportView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    let subject: SpyderReportSubject
    let ticket: SpyderIdentitySessionTicket
    let request: SpyderMessageRequest?
    @State private var reason: SpyderReportReason?
    @State private var job: Task<Void, Never>?
    @State private var retry = SpyderMessengerDraftRetry()
    @State private var queued = false
    @State private var issue: String?
    @State private var receipt: (id: String, state: String)?
    @State private var visible = false
    @State private var active = false
    @State private var captured = UIScreen.main.isCaptured
    @AccessibilityFocusState private var statusFocused: Bool

    private var direct: Bool {
#if SPYDER_MESSENGER_V2
        SpyderCaseService.configured
#else
        false
#endif
    }
    private var destination: String? {
#if SPYDER_MESSENGER_V2
        SpyderCaseService.host
#else
        nil
#endif
    }

    // Only the signed app configuration may nominate a moderator.
    private var moderator: SpyderIdentityInvite? {
        SpyderReportReason.moderator(configured: Bundle.main.object(forInfoDictionaryKey: "SpyderModerationInvite") as? String,
                                     owner: ticket.identityID, target: subject.target.identity)
    }
    private var currentOwner: Bool {
        ticket.identityID == subject.owner && access.isCurrentIdentity(ticket, active: true) &&
        chat.isCandidateReady(for: ticket) && chat.candidateMessageEpoch == subject.epoch
    }
    private var current: Bool {
        guard visible, active, !captured, currentOwner else { return false }
        if let request {
            return chat.messageRequests.contains(request) &&
                subject.matches(owner: chat.activePersonaID, epoch: chat.candidateMessageEpoch,
                                name: request.name, identity: request.identity)
        }
        guard let person = chat.contacts.first(where: { $0.id == subject.target.identity }) else { return false }
        return subject.matches(owner: chat.activePersonaID, epoch: chat.candidateMessageEpoch,
                               name: person.username ?? person.name, identity: person.id)
    }
    private var casePath: String {
        sidText("Spider ID → Настройки → Мои обращения", "Spider ID → Settings → My requests", "Spider ID → Sozlamalar → Murojaatlarim")
    }
    private func label(_ value: SpyderReportReason) -> String {
        switch value {
        case .spam: return sidText("Спам", "Spam", "Spam")
        case .impersonation: return sidText("Выдаёт себя за другого", "Impersonation", "Boshqa shaxs nomidan yozmoqda")
        case .harassment: return sidText("Оскорбления или угрозы", "Harassment or threats", "Haqorat yoki tahdid")
        case .other: return sidText("Другое", "Other", "Boshqa")
        }
    }

    var body: some View {
        Form {
            if captured {
                Label(sidText("Останови запись экрана, чтобы открыть жалобу.", "Stop screen capture to view your report.", "Shikoyatni ko‘rish uchun ekran yozuvini to‘xtating."), systemImage: "lock")
            } else if currentOwner {
                Section {
                    Text(verbatim: subject.target.name).font(.title3.bold()).textSelection(.enabled)
                } footer: {
                    Text(sidText("Жалоба не меняет настройки блокировки.", "Reporting keeps your block settings unchanged.", "Shikoyat bloklash sozlamalarini o‘zgartirmaydi."))
                }
                if let receipt {
                    Section {
                        Label(receipt.state, systemImage: "doc.text").accessibilityFocused($statusFocused)
                        Text(verbatim: receipt.id).font(.footnote.monospaced()).textSelection(.enabled)
                        Text(casePath).foregroundStyle(WalletTheme.secondary).font(.subheadline)
                    }.accessibilityIdentifier("report.receipt")
                    done
                } else if queued {
                    Text(sidText("Жалоба добавлена в очередь отправки.", "Report queued for sending.", "Shikoyat yuborish navbatiga qo‘shildi."))
                        .accessibilityFocused($statusFocused)
                    done
                } else if !current && active && visible {
                    Text(sidText("Данные собеседника изменились. Открой профиль заново.", "Contact details changed. Reopen the profile.", "Suhbatdosh ma’lumotlari o‘zgardi. Profilni qayta oching."))
                    done
                } else {
                    reasons
                    if direct {
                        signedDisclosure
                    } else if let reason {
                        legacyDisclosure(reason)
                    }
                    if let reason, direct || moderator != nil { action(reason) }
                }
            } else {
                Text(sidText("Сеанс изменился. Снова открой чат.", "Your session changed. Reopen the chat.", "Seans o‘zgardi. Chatni qayta oching."))
                done
            }
        }
        .navigationTitle(sidText("Жалоба", "Report", "Shikoyat")).navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(WalletTheme.canvas)
        .tint(WalletTheme.ink)
        .privacySensitive().spyderConcealWhenInactive()
        .onAppear { visible = true; active = phase == .active; captured = UIScreen.main.isCaptured }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            captured = UIScreen.main.isCaptured
            if captured, let running = job {
                running.cancel()
                job = nil
                issue = failureMessage(nil)
            }
        }
        .onChange(of: access.identitySessionEpoch) { _, _ in stop(); dismiss() }
        .onChange(of: access.unlocked) { _, unlocked in if !unlocked { stop(); dismiss() } }
        .onChange(of: phase) { _, next in
            active = next == .active
            if next == .background { stop(); dismiss() }
        }
        .onDisappear { stop() }
    }

    private var done: some View {
        Button { dismiss() } label: {
            Text(sidText("Готово", "Done", "Tayyor"))
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
    }

    private var reasons: some View {
        Section(sidText("Выбери причину", "Choose a reason", "Sababni tanlang")) {
            ForEach(SpyderReportReason.allCases, id: \.self) { value in
                Button {
                    guard current, job == nil else { return }
                    issue = nil
                    reason = value
                } label: {
                    HStack {
                        Text(label(value)).multilineTextAlignment(.leading)
                        Spacer()
                        if value == reason {
                            Image(systemName: "checkmark").font(.body.bold()).accessibilityHidden(true)
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(job != nil || !current)
                .accessibilityAddTraits(reason == value ? .isSelected : [])
                .accessibilityIdentifier("report.reason." + value.rawValue)
            }
        }
    }

    private func identity(_ title: String, _ id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(WalletTheme.secondary)
            Text(verbatim: id).font(.footnote.monospaced()).textSelection(.enabled)
        }
    }

    private var signedDisclosure: some View {
        Section(sidText("Что увидит модератор", "What moderators receive", "Moderatorga yuboriladi")) {
            Text(sidText("Причина и оба публичных ID. Для проверки отправим открытый сертификат устройства, подпись, номер и время обращения.",
                        "The reason and both public IDs. We’ll include the public device certificate, signature, request number and time for verification.",
                        "Sabab va ikkala ochiq ID. Tekshiruv uchun qurilmaning ochiq sertifikati, imzo, murojaat raqami va vaqti yuboriladi."))
            Text(sidText("Имена, сообщения и вложения в жалобу не входят.",
                        "Names, messages and attachments are excluded.",
                        "Ismlar, xabarlar va fayllar shikoyatga kiritilmaydi.")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
            DisclosureGroup(sidText("Проверить адрес и ID", "Check destination and IDs", "Manzil va ID larni tekshirish")) {
                if let host = destination { Text(verbatim: host).textSelection(.enabled) }
                identity(sidText("Собеседник", "Contact", "Suhbatdosh"), subject.target.identity)
                identity(sidText("Твой ID", "Your ID", "Sizning ID raqamingiz"), ticket.identityID)
            }.frame(minHeight: 44)
        }
    }

    private func legacyDisclosure(_ reason: SpyderReportReason) -> some View {
        let summary = reason.summary(for: subject.target)
        return Section(sidText("Содержание отчёта", "Report contents", "Hisobot tarkibi")) {
            Text(verbatim: summary).font(.footnote.monospaced()).textSelection(.enabled)
            Text(sidText("Текст переписки и вложения не включены.", "Messages and attachments are excluded.", "Xabar va fayllar kiritilmaydi."))
                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            if let moderator {
                Text(sidText("Отчёт уйдёт от твоего имени в чат с \(moderator.name).",
                             "You’ll send this report from your account to \(moderator.name).",
                             "Hisobot sizning nomingizdan \(moderator.name) ga yuboriladi."))
                identity(sidText("Модератор", "Moderator", "Moderator"), moderator.identity)
            } else {
                Text(sidText("Прямой канал модерации не настроен. Выбери, куда передать отчёт. Автоматически он не отправляется.",
                             "Direct reporting is unavailable. Choose where to share the report. Nothing is sent automatically.",
                             "Moderator kanali sozlanmagan. Hisobotni qayerga yuborishni tanlang. U avtomatik yuborilmaydi."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                ShareLink(item: summary) {
                    Label(sidText("Поделиться отчётом", "Share report", "Hisobotni ulashish"), systemImage: "square.and.arrow.up")
                        .frame(minHeight: 44)
                }.disabled(!current).accessibilityIdentifier("report.share")
            }
        }
    }

    private func action(_ selected: SpyderReportReason) -> some View {
        Section {
            if job != nil {
                ProgressView(sidText("Отправляем жалобу…", "Submitting report…", "Shikoyat yuborilmoqda…"))
            } else {
                if let issue {
                    Text(issue)
                        .accessibilityFocused($statusFocused)
                    if direct { Text(casePath).font(.subheadline).foregroundStyle(WalletTheme.secondary) }
                }
                Button(issue != nil ? sidText("Повторить", "Retry", "Qayta urinish") :
                          sidText("Отправить жалобу", "Submit report", "Shikoyatni yuborish")) { send(selected) }
                    .buttonStyle(SpyderActionButtonStyle()).disabled(!current)
                    .accessibilityIdentifier("report.submit")
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
    }

    private func failureMessage(_ error: Error?) -> String {
        if let auth = error as? LAError, [.userCancel, .appCancel, .systemCancel].contains(auth.code) {
            return sidText("Подтверждение отменено. Жалоба не отправлена.", "Confirmation cancelled. The report was not sent.", "Tasdiqlash bekor qilindi. Shikoyat yuborilmadi.")
        }
        if let failure = error as? SpyderCaseError {
            switch failure {
            case .busy:
                return sidText("Сервис занят. Повтори позже.", "The service is busy. Try again later.", "Xizmat band. Keyinroq qayta urining.")
            case .full, .conflict:
                return sidText("Проверь предыдущие обращения перед повтором.", "Check previous requests before retrying.", "Qayta urinishdan oldin avvalgi murojaatlarni tekshiring.")
            default: break
            }
        }
        return sidText("Не удалось подтвердить отправку. Повтори попытку.", "Couldn’t confirm submission. Try again.", "Yuborish tasdiqlanmadi. Qayta urining.")
    }

    private func stop() {
        visible = false
        job?.cancel()
        job = nil
    }

    private func send(_ selected: SpyderReportReason) {
        guard current, job == nil, receipt == nil, !queued, selected == reason else { return }
        issue = nil
        statusFocused = false
        job = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    job = nil
                    statusFocused = true
                }
            }
            guard !Task.isCancelled, current else { return }
            do {
#if SPYDER_MESSENGER_V2
                if direct {
                    let value = try await SpyderCaseService.report(ticket: ticket, target: subject.target.identity,
                        reason: selected.rawValue, access: access, active: { current })
                    guard !Task.isCancelled, currentOwner, visible else { return }
                    guard value.kind == "report" else { throw SpyderCaseError.invalidReceipt }
                    receipt = (value.id, value.localizedState)
                    return
                }
#endif
                if let moderator {
                    let summary = selected.summary(for: subject.target)
                    let client = retry.identifier(for: summary)
                    let person = try await chat.openCandidateChat(name: moderator.name, expectedIdentity: moderator.identity, requiredEpoch: subject.epoch)
                    guard !Task.isCancelled, current, person.id == moderator.identity else { return }
                    try await chat.establishCandidateSession(peer: person.id, requiredEpoch: subject.epoch)
                    guard !Task.isCancelled, current else { return }
                    let committed = await chat.sendMessage(to: person.id, text: summary, clientID: client, requiredEpoch: subject.epoch)
                    guard !Task.isCancelled, currentOwner, visible else { return }
                    queued = committed
                    if !committed { issue = failureMessage(nil) }
                }
            } catch {
                if !Task.isCancelled, currentOwner, visible { issue = failureMessage(error) }
            }
        }
    }
}
