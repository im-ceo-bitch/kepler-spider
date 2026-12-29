import SwiftUI

/// The request inbox contains names only. Explicit reveal fetches a bounded
/// local excerpt, with no media, remote resources, read receipts or typing.
@MainActor struct SpyderMessageRequestsView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let ticket: SpyderIdentitySessionTicket
    let epoch: Int
    let onOpen: (SpyderChatPerson) -> Void
    @State private var selection: SpyderMessageRequest?
    @State private var started = false
    @State private var showingBlock = false
    @State private var issue: String?
    @State private var busy = false
    @State private var action: Task<Void, Never>?
    @State private var preview: (String, Bool)?
    @State private var loading = false
    @State private var previewFailed = false
    @State private var reveal: UUID?
    @AccessibilityFocusState private var previewFocused: Bool
    private var current: Bool {
        phase == .active && access.isCurrentIdentity(ticket, active: true) &&
        chat.isCandidateReady(for: ticket) && chat.candidateMessageEpoch == epoch
    }
    private var title: String { sidText("Запросы на переписку", "Message requests", "Xabar so‘rovlari") }

    var body: some View {
        NavigationStack {
            Group {
                if let selected = selection {
                    detail(selected)
                } else {
                    List(chat.messageRequests) { request in
                        Button { select(request) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(WalletTheme.secondary)
                                Text(verbatim: request.name + ".spyder").font(.body.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(WalletTheme.secondary)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("requests.person." + request.name)
                    }.listStyle(.plain)
                }
            }
            .background(WalletTheme.canvas)
            .foregroundStyle(WalletTheme.ink)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selection != nil && chat.messageRequests.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(sidText("Назад", "Back", "Orqaga")) { select(nil) }.disabled(busy)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sidText("Готово", "Done", "Tayyor")) { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
        .onAppear {
            if !started, chat.messageRequests.count == 1 { select(chat.messageRequests.first) }
            started = true
        }
        .onChange(of: chat.messageRequests) { _, _ in reconcileSelection() }
        .onChange(of: busy) { _, working in if !working { reconcileSelection() } }
        .onDisappear { action?.cancel(); action = nil; conceal() }
        .onChange(of: phase) { _, value in
            if value == .active { reconcileSelection() }
            else { conceal() }
            if value == .background { action?.cancel(); dismiss() }
        }
        .privacySensitive().spyderConcealWhenInactive()
    }

    private func reconcileSelection() {
        guard current, !busy else { return }
        let list = chat.messageRequests
        if list.isEmpty { dismiss() }
        else if let selection, !list.contains(selection) { select(nil) }
    }

    private func select(_ request: SpyderMessageRequest?) {
        guard !busy else { return }
        selection = request
        conceal()
        issue = nil
        showingBlock = false
    }

    private func conceal() {
        previewFocused = false
        preview = nil
        reveal = nil
        loading = false
        previewFailed = false
    }

    private func detail(_ request: SpyderMessageRequest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(verbatim: request.name + ".spyder").font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text(sidText("Собеседник увидит отметку о прочтении только после принятия запроса, если она включена.",
                             "Read receipts are possible only after you accept, if enabled.",
                             "O‘qilganlik belgisi yoqilgan bo‘lsa, faqat so‘rov qabul qilingach ko‘rinadi."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                previewControls
                if let issue { Text(issue).font(.subheadline).foregroundStyle(WalletTheme.accentText) }
                if busy { ProgressView().frame(maxWidth: .infinity) }
                VStack(spacing: 10) {
                    Button(sidText("Принять и открыть чат", "Accept and open chat", "Qabul qilish va chatni ochish")) {
                        decide(request, .accept)
                    }.buttonStyle(SpyderActionButtonStyle()).accessibilityIdentifier("requests.accept")
                    Button(sidText("Отклонить", "Decline", "Rad etish")) { decide(request, .decline) }
                        .buttonStyle(SpyderActionButtonStyle(.secondary)).accessibilityIdentifier("requests.decline")
                    Button(role: .destructive) { showingBlock = true } label: {
                        Label(sidText("Заблокировать", "Block", "Bloklash"), systemImage: "nosign")
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(WalletTheme.accentText).accessibilityIdentifier("requests.block")
                }.disabled(busy || !current)
                if let subject = SpyderReportSubject(name: request.name, identity: request.identity,
                                                     owner: ticket.identityID, epoch: epoch) {
                    NavigationLink {
                        SpyderReportView(subject: subject, ticket: ticket, request: request)
                    } label: {
                        Label(sidText("Пожаловаться", "Report", "Shikoyat qilish"), systemImage: "flag")
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(busy || !current).accessibilityIdentifier("requests.report")
                }
            }.frame(maxWidth: 540, alignment: .leading).padding(WalletTheme.pageInset).frame(maxWidth: .infinity)
        }
        .confirmationDialog(sidText("Заблокировать эту переписку?", "Block this conversation?", "Bu suhbat bloklansinmi?"),
                            isPresented: $showingBlock, titleVisibility: .visible) {
            Button(sidText("Заблокировать", "Block", "Bloklash"), role: .destructive) { decide(request, .block) }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        } message: {
            Text(sidText("Новые сообщения в этой переписке на этом устройстве будут заблокированы.",
                         "New messages in this conversation will be blocked on this device.",
                         "Ushbu qurilmada bu suhbatdagi yangi xabarlar bloklanadi."))
        }
        .onDisappear { conceal() }
        .task(id: current ? reveal : nil) {
            guard current, let attempt = reveal, selection == request else { return }
            loading = true
            do {
                let excerpt = try await chat.previewMessageRequest(request, requiredEpoch: epoch)
                guard !Task.isCancelled, current, selection == request, reveal == attempt else { return }
                preview = (SpyderRequestPreview.text(excerpt.0), excerpt.1)
                previewFailed = false
                previewFocused = true
            } catch {
                guard !Task.isCancelled, current, selection == request, reveal == attempt else { return }
                previewFailed = true
                previewFocused = true
            }
            loading = false
        }
    }

    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let (text, attachment) = preview {
                if !text.isEmpty {
                    Text(verbatim: text).fixedSize(horizontal: false, vertical: true).accessibilityFocused($previewFocused)
                } else if !attachment {
                    Text(sidText("Нет текста для просмотра", "No text to preview", "Ko‘rsatish uchun matn yo‘q"))
                        .accessibilityFocused($previewFocused)
                }
                if attachment {
                    Label(sidText("Вложение скрыто", "Attachment hidden", "Ilova yashirildi"), systemImage: "paperclip")
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                Button { conceal() } label: {
                    Text(sidText("Скрыть текст", "Hide text", "Matnni yashirish"))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("requests.conceal")
            } else if loading {
                ProgressView(sidText("Открываем текст…", "Opening text…", "Matn ochilmoqda…"))
            } else {
                Text(previewFailed
                     ? sidText("Не удалось открыть текст. Запрос остаётся в списке.", "Couldn’t open the text. The request is still in your list.", "Matn ochilmadi. So‘rov ro‘yxatda qoldi.")
                     : sidText("Текст от незнакомого отправителя скрыт.", "Text from an unknown sender is hidden.", "Notanish yuboruvchining matni yashirildi."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    .accessibilityFocused($previewFocused)
                Button {
                    guard current, !busy, !loading else { return }
                    reveal = UUID()
                } label: {
                    Label(previewFailed ? sidText("Повторить", "Retry", "Qayta urinish") :
                            sidText("Показать отрывок", "Preview text", "Matnni ko‘rish"), systemImage: "eye")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.disabled(busy || !current).accessibilityIdentifier("requests.reveal")
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("requests.preview")
    }

    private func decide(_ request: SpyderMessageRequest, _ decision: SpyderRequestDecision) {
        guard current, selection == request, !busy else { return }
        busy = true
        issue = nil
        action = Task { @MainActor in
            defer { busy = false; action = nil }
            do {
                let person = try await chat.resolveMessageRequest(request, decision: decision, requiredEpoch: epoch)
                guard !Task.isCancelled, current else { return }
                if let person { onOpen(person) }
                dismiss()
            } catch {
                guard !Task.isCancelled, current else { return }
                issue = (error as? SpyderFirstMessageError) == .capacity
                    ? sidText("Достигнут лимит сохранённых контактов. Запрос сохранён.", "Your saved contacts are full. This request was kept.", "Saqlangan kontaktlar limiti to‘ldi. So‘rov saqlandi.")
                    : sidText("Не удалось подтвердить действие. Обнови список и повтори.", "Couldn’t confirm this action. Refresh the list and try again.", "Amalni tasdiqlab bo‘lmadi. Ro‘yxatni yangilab qayta urining.")
            }
        }
    }
}
