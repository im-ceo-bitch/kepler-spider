import SwiftUI
import UIKit
import PhotosUI
import CoreTransferable
import UniformTypeIdentifiers
import ImageIO
import Vision
#if !targetEnvironment(macCatalyst)
import VisionKit
import AVFoundation
#endif

/// One candidate navigation root shared by Wallet and identity-only mode.
/// The legacy chat setup, invite codes and financial actions are not mounted.
@MainActor struct SpyderCandidateChatsRoot: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var deferredAccount = ""
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    let isActive: Bool
    var contactsOnly = false
    var notificationOpen: Binding<UUID?>? = nil
    var incomingInvite: Binding<String?>? = nil
    var onRootAvailability: ((Bool) -> Void)? = nil
    var onInterruptedInvite: (() -> Void)? = nil
    @State private var routeEpoch: Int?
    @State private var path: [WalletContact] = []
    @State private var directory = false
    @State private var directoryInvite: String?
    @State private var routeOwner: String?
    @State private var pending: WalletContact?
    private struct RecoveryRequest: Identifiable {
        let ticket: SpyderIdentitySessionTicket
        var id: UUID { ticket.epoch }
    }
    @State private var recoveryRequest: RecoveryRequest?
    private struct RequestInbox: Identifiable {
        let ticket: SpyderIdentitySessionTicket
        let epoch: Int
        var id: UUID { ticket.epoch }
    }
    @State private var requestInbox: RequestInbox?
    @State private var query = ""
    @State private var filter = SpyderInboxFilter.all
    private var archived: Bool { filter == .archived }
    private var unreadOnly: Bool { filter == .unread }
    private var showHiddenContacts: Bool { filter == .hidden }
    @State private var runningQuery: SearchScope?
    @State private var searchIssue = false
    @State private var searchRetry = 0
    @State private var organizeFailure = false
    @State private var organizing: Set<String> = []
    @State private var feedback = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var globalMatches: [String: [SpyderServerMessage]] = [:]
    @State private var globalSearching = false
    @State private var initialMessage: String?
    @State private var resumeOwner: String?
    @State private var resumePeer: String?
    @State private var readingPositions = SpyderReadingPositions()
    @Environment(\.dynamicTypeSize) private var typeSize

    private var ready: Bool {
        pendingAccount.isEmpty && chat.isCandidateReady(for: access.identityTicket) && access.unlocked && access.sessionReady && access.identityTicket?.identityID == chat.activePersonaID
    }
    private var filterName: String {
        switch filter {
        case .all: return contactsOnly ? sidText("Все контакты", "All contacts", "Barcha kontaktlar") : sidText("Все чаты", "All chats", "Barcha chatlar")
        case .unread: return sidText("Непрочитанные", "Unread", "O‘qilmagan")
        case .archived: return sidText("Архив", "Archive", "Arxiv")
        case .hidden: return sidText("Скрытые контакты", "Hidden contacts", "Yashirin kontaktlar")
        }
    }
    private var filterMenu: some View {
        Menu {
            Picker(sidText("Показать", "Show", "Ko‘rsatish"), selection: $filter) {
                Text(contactsOnly ? sidText("Все контакты", "All contacts", "Barcha kontaktlar") :
                     sidText("Все чаты", "All chats", "Barcha chatlar")).tag(SpyderInboxFilter.all)
                if contactsOnly {
                    Label(sidText("Скрытые контакты", "Hidden contacts", "Yashirin kontaktlar"), systemImage: "eye.slash").tag(SpyderInboxFilter.hidden)
                } else {
                    Label(sidText("Непрочитанные", "Unread", "O‘qilmagan"), systemImage: "envelope.badge").tag(SpyderInboxFilter.unread)
                    Label(sidText("Архив", "Archive", "Arxiv"), systemImage: "archivebox").tag(SpyderInboxFilter.archived)
                }
            }
        } label: {
            Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(sidText("Фильтр списка", "List filter", "Ro‘yxat filtri"))
        .accessibilityValue(filterName)
        .accessibilityIdentifier(contactsOnly ? "contacts.filter" : "chats.filter")
    }

    @ViewBuilder private var activeFilter: some View {
        if filter != .all {
            Button { filter = .all } label: {
                HStack {
                    Text(filterName).font(.subheadline.weight(.semibold))
                    Spacer()
                    Image(systemName: "xmark.circle.fill").foregroundStyle(WalletTheme.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(sidText("Сбросить фильтр", "Clear filter", "Filtrni bekor qilish"))
                .accessibilityValue(filterName).accessibilityIdentifier("inbox.clearFilter")
                .listRowBackground(Color.clear)
        }
    }

    private func includes(_ id: String, unread: Int) -> Bool {
        guard let state = chat.nativeChatState[id] else { return false }
        return filter.includes(contacts: contactsOnly, archived: state.archived,
                               hidden: state.hidden_contact == true,
                               unread: SpyderInboxPolicy.visibleUnread(unread, blocked: state.privacy?.blocked))
    }
    private func filteredContacts(_ index: [String: SpyderConversationSummary]) -> [SpyderChatPerson] {
        let term = SpyderInboxPolicy.nameTerm(query)
        let matches: [(person: SpyderChatPerson, key: SpyderInboxKey)] = chat.contacts.compactMap { person in
            let name = person.username ?? person.name
            let summary = index[person.id]
            guard includes(person.id, unread: summary?.unread_count ?? 0),
                  term.isEmpty || person.name.localizedCaseInsensitiveContains(term) || name.localizedCaseInsensitiveContains(term) else { return nil }
            let state = chat.nativeChatState[person.id]
            let priority = contactsOnly ? state?.favorite_contact == true : state?.pinned == true
            return (person, SpyderInboxKey(id: person.id, name: name, priority: priority,
                                         timestamp: contactsOnly ? "" : (summary?.lastTimestamp ?? "")))
        }
        return matches.sorted { $0.key.precedes($1.key) }.map { $0.person }
    }

    private struct SearchScope: Equatable {
        let term: String
        let epoch: Int
        let owner: String
        let peers: [String]
        let retry: Int
    }
    private var searchScope: SearchScope? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !contactsOnly, ready, isActive, phase == .active, path.isEmpty, !directory,
              term.count >= 2, let epoch = chat.candidateMessageEpoch, let owner = chat.activePersonaID else { return nil }
        let ids = chat.conversations.compactMap { summary -> String? in
            guard includes(summary.id, unread: summary.unread_count),
                  chat.nativeChatState[summary.id]?.privacy?.blocked == false else { return nil }
            return summary.id
        }
        return SearchScope(term: term, epoch: epoch, owner: owner, peers: ids, retry: searchRetry)
    }
    private func findHistory(_ scope: SearchScope?) async {
        globalMatches = [:]
        globalSearching = false
        searchIssue = false
        runningQuery = scope
        guard let scope else { return }
        globalSearching = true
        defer { if !Task.isCancelled && runningQuery == scope { globalSearching = false } }
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        guard !Task.isCancelled, scope == searchScope else { return }
        let complete = await chat.searchNativeHistory(scope.term, peers: scope.peers, requiredEpoch: scope.epoch) { batch in
            guard !Task.isCancelled, runningQuery == scope, scope == searchScope else { return }
            globalMatches.merge(batch) { _, latest in latest }
        }
        if !Task.isCancelled, runningQuery == scope { searchIssue = !complete }
    }

    @ViewBuilder private var historySection: some View {
        if let scope = searchScope, scope == runningQuery {
            Section {
                if searchIssue {
                    Button(sidText("Не все чаты проверены. Повторить поиск", "Some chats couldn’t be searched. Retry", "Ayrim chatlar tekshirilmadi. Qayta qidirish")) {
                        searchRetry &+= 1
                    }.frame(minHeight: 44)
                } else if globalSearching {
                    ProgressView(sidText("Ищем в сообщениях…", "Searching messages…", "Xabarlar qidirilmoqda…"))
                } else if globalMatches.isEmpty {
                    Text(sidText("Сообщения не найдены", "No matching messages", "Xabar topilmadi")).foregroundStyle(WalletTheme.secondary)
                }
                ForEach(chat.contacts.filter { globalMatches[$0.id] != nil }) { person in
                    ForEach(globalMatches[person.id] ?? []) { message in
                        Button {
                            guard scope == searchScope else { return }
                            showConversation(person, message: message.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: person.username ?? person.name).font(.subheadline.weight(.semibold))
                                Text(verbatim: SpyderInboxPolicy.snippet(message.text, term: scope.term))
                                    .lineLimit(typeSize.isAccessibilitySize ? nil : 3).foregroundStyle(WalletTheme.secondary)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("inbox.messageMatch")
                    }
                }
            } header: { Text(sidText("Сообщения", "Messages", "Xabarlar")) } footer: {
                Text(sidText("Поиск по доступной истории на устройстве. Более ранние сообщения можно загрузить в чате.",
                             "Search covers the history available on this device. Load older messages in the chat.",
                             "Qidiruv qurilmadagi mavjud tarixni qamraydi. Avvalgi xabarlarni chatda yuklash mumkin."))
            }
        }
    }

    private func showConversation(_ person: SpyderChatPerson, message: String? = nil) {
        routeOwner = chat.activePersonaID
        guard permits(person.id), let epoch = chat.candidateMessageEpoch else { return }
        clearResume()
        routeEpoch = epoch
        initialMessage = message
        path = [contact(person)]
    }
    private func listRow(_ person: SpyderChatPerson, summary: SpyderConversationSummary?) -> some View {
        let state = chat.nativeChatState[person.id]
        let pinned = contactsOnly ? state?.favorite_contact == true : state?.pinned == true
        let stored = contactsOnly ? state?.hidden_contact == true : state?.archived == true
        let pinText = contactsOnly
            ? (pinned ? sidText("Убрать из избранных", "Remove from favorites", "Sevimlilardan olib tashlash") : sidText("В избранные", "Add to favorites", "Sevimlilarga qo‘shish"))
            : (pinned ? sidText("Открепить чат", "Unpin chat", "Chatni ajratish") : sidText("Закрепить чат", "Pin chat", "Chatni mahkamlash"))
        let storeText = contactsOnly
            ? (stored ? sidText("Вернуть контакт", "Unhide contact", "Kontaktni ko‘rsatish") : sidText("Скрыть контакт", "Hide contact", "Kontaktni yashirish"))
            : (stored ? sidText("Вернуть из архива", "Unarchive", "Arxivdan chiqarish") : sidText("В архив", "Archive", "Arxivlash"))
        let pinIcon = contactsOnly ? (pinned ? "star.slash" : "star") : (pinned ? "pin.slash" : "pin")
        let storeIcon = contactsOnly ? (stored ? "eye" : "eye.slash") : (stored ? "tray.and.arrow.up" : "archivebox")
        let pin = { organize(person.id, contactsOnly ? .favoriteContact(!pinned) : .pin(!pinned)) }
        let store = { organize(person.id, contactsOnly ? .hideContact(!stored) : .archive(!stored)) }
        return Button { showConversation(person) } label: {
            conversationRow(person, summary: summary)
        }.buttonStyle(.plain).listRowBackground(Color.clear)
            .accessibilityIdentifier(contactsOnly ? "contacts.row" : "chats.row")
            .contextMenu {
                Button(action: pin) { Label(pinText, systemImage: pinIcon) }
                Button(action: store) { Label(storeText, systemImage: storeIcon) }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button(action: pin) { Label(pinText, systemImage: pinIcon) }.tint(.indigo)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(action: store) { Label(storeText, systemImage: storeIcon) }.tint(.gray)
            }
    }

    private func ownsRoute(_ peer: String) -> Bool {
        phase != .background && SpyderInboxPolicy.canKeepRoute(ready: ready, owner: routeOwner,
            currentOwner: chat.activePersonaID, epoch: routeEpoch, currentEpoch: chat.candidateMessageEpoch,
            peer: peer, known: chat.contacts.contains { $0.id == peer })
    }
    private func permits(_ peer: String) -> Bool {
        SpyderMessengerSessionPolicy.permits(candidate: chat.usesCandidateEvents, ready: ready,
            active: isActive && phase == .active, owner: routeOwner, current: chat.activePersonaID,
            peer: peer, knownPeers: Set(chat.contacts.map(\.id)))
    }
    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if ready { inbox }
                else { unavailable }
            }
            .background(WalletTheme.canvas)
            .spyderConcealWhenInactive()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SpyderRootHeader(title: contactsOnly ? String(localized: "Контакты", locale: locale) : String(localized: "Чаты", locale: locale)) }
                if ready && (!chat.contacts.isEmpty || filter != .all) {
                    ToolbarItem(placement: .topBarTrailing) { filterMenu }
                }
                if ready {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: startDirectory) {
                            Image(systemName: "square.and.pencil").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel(sidText("Новый чат", "New chat", "Yangi chat")).accessibilityIdentifier("chats.new")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { SpyderRootMark() }
            }
            .navigationDestination(for: WalletContact.self) { contact in
                if ownsRoute(contact.id) {
                    ChatDetailView(contact: contact, onBack: { if !path.isEmpty { path.removeLast() } }, initialMessageID: initialMessage, runtimeEpoch: chat.candidateMessageEpoch, readingPositions: readingPositions)
                        .id(chat.candidateMessageEpoch)
                        .environment(\.spyderChatSectionActive, isActive && !directory)
                        .toolbar(.hidden, for: .tabBar)
                } else {
                    ContentUnavailableView { Label(sidText("Чат недоступен", "Chat unavailable", "Chat mavjud emas"), systemImage: "lock.shield") }
                }
            }
        }
        .sheet(isPresented: $directory, onDismiss: openPending) {
            SpyderCandidateDirectoryView(owner: routeOwner, initialInvite: directoryInvite, initialQuery: query) { person in
                guard permits(person.id) else { return }
                pending = contact(person); directory = false
            }
        }
        .sheet(item: $requestInbox, onDismiss: openPending) { inbox in
            if ready, isActive, access.identityTicket == inbox.ticket, chat.candidateMessageEpoch == inbox.epoch {
                SpyderMessageRequestsView(ticket: inbox.ticket, epoch: inbox.epoch) { person in
                    guard permits(person.id), access.identityTicket == inbox.ticket, chat.candidateMessageEpoch == inbox.epoch else { return }
                    pending = contact(person)
                }
            }
        }
        .sheet(item: $recoveryRequest) { request in
            if ready, isActive, phase != .background, access.identityTicket == request.ticket {
                NavigationStack { SpiderRecoveryPhraseView() }
            }
        }
        .task(id: searchScope) { await findHistory(searchScope) }
        .sensoryFeedback(.selection, trigger: feedback)
        .alert(sidText("Изменение не сохранено", "Change not saved", "O‘zgarish saqlanmadi"), isPresented: $organizeFailure) {
            Button(sidText("Закрыть", "Close", "Yopish")) {}
        } message: {
            Text(sidText("Обнови список и повтори действие.", "Refresh the list and try again.", "Ro‘yxatni yangilab qayta urining."))
        }
        .onAppear { onRootAvailability?(path.isEmpty && !directory); consumeInvite() }
        .onChange(of: notificationOpen?.wrappedValue, initial: true) { _, _ in consumeNotification() }
        .onChange(of: incomingInvite?.wrappedValue) { _, _ in consumeInvite() }
        .onChange(of: path.isEmpty) { _, empty in onRootAvailability?(empty && !directory) }
        .onChange(of: directory) { _, shown in onRootAvailability?(path.isEmpty && !shown) }
        .onChange(of: chat.activePersonaID) { _, owner in
            if let owner, owner != resumeOwner { clearResume(); reset() }
            else if owner == nil { suspendRoute() }
            restoreRoute()
        }
        .onChange(of: ready) { _, value in if value { restoreRoute(); consumeInvite() } else { suspendRoute() } }
        .onChange(of: chat.contacts.map(\.id)) { _, _ in restoreRoute() }
        .onChange(of: phase) { _, value in if value == .background { suspendRoute() } else if value == .active { restoreRoute(); consumeInvite() } }
        .onChange(of: chat.candidateMessageEpoch) { old, next in
            readingPositions.reset()
            if old != nil, next != nil, old != next { clearResume(); reset() }
        }
        .onChange(of: access.identitySessionEpoch) { _, _ in
            readingPositions.reset()
            // Resume only the same canonical owner after a background pause.
            // Never carry a directory/search sheet into a different session.
            suspendRoute()
            if resumeOwner != access.identityTicket?.identityID { clearResume() }
        }
        .onChange(of: access.unlocked) { _, value in if !value { clearResume(); reset() } }
        .onChange(of: isActive) { _, value in
            if !value { closeTransientViews() }
            else { restoreRoute(); consumeInvite() }
        }
        .onDisappear { closeTransientViews(); onRootAvailability?(false) }
    }
    // Use only the existing, verified inbox projection. An added contact, a
    // draft or a queued outgoing message is not evidence of a conversation.
    private func recoveryOwner(_ contacts: [SpyderChatPerson], index: [String: SpyderConversationSummary]) -> SpyderIdentitySessionTicket? {
        guard !contactsOnly, isActive, phase == .active, path.isEmpty, !directory, pending == nil,
              !archived, !unreadOnly, !showHiddenContacts, query.isEmpty, ready,
              !SpiderGenesisPolicy.registrationPending(), let ticket = access.identityTicket else { return nil }
        let exchanged = contacts.contains { peer in
            guard peer.id != ticket.identityID, let state = chat.nativeChatState[peer.id],
                  state.hidden_contact == false, !state.archived, state.privacy?.blocked == false,
                  let summary = index[peer.id], !summary.preferences.hidden,
                  let message = summary.nativeLastMessage, message.verified, message.queued != true,
                  message.nativeAttachment != nil || !message.text.isEmpty else { return false }
            if message.sender_id == peer.id { return message.recipient_id == ticket.identityID }
            return message.sender_id == ticket.identityID && message.recipient_id == peer.id &&
                (message.delivered_at != nil || message.read_at != nil)
        }
        return exchanged ? ticket : nil
    }
    @ViewBuilder private var incomingSection: some View {
        if !contactsOnly && !archived && !unreadOnly && query.isEmpty {
            if !chat.messageRequests.isEmpty {
                Button {
                    guard ready, isActive, phase == .active, path.isEmpty,
                          let ticket = access.identityTicket, let epoch = chat.candidateMessageEpoch else { return }
                    routeOwner = ticket.identityID
                    pending = nil
                    requestInbox = RequestInbox(ticket: ticket, epoch: epoch)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "envelope.badge").font(.title3).foregroundStyle(WalletTheme.accentText)
                        Text(sidText("Запросы на переписку", "Message requests", "Xabar so‘rovlari"))
                            .font(.body.weight(.medium)).foregroundStyle(WalletTheme.ink)
                        Spacer()
                        Text("\(chat.messageRequests.count)").font(.subheadline.monospacedDigit()).foregroundStyle(WalletTheme.secondary)
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(WalletTheme.secondary)
                    }.frame(minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(.plain).listRowBackground(Color.clear)
                    .accessibilityIdentifier("chats.requests")
            }
        }
    }

    @ViewBuilder private var restorationNotice: some View {
        if query.isEmpty && !unreadOnly && !archived && !showHiddenContacts {
            switch chat.contactRecovery {
            case .complete: EmptyView()
            case .loading(let count):
                ProgressView(sidText("Восстанавливаем контакты. Осталось \(count)", "Restoring contacts. \(count) remaining", "Kontaktlar tiklanmoqda. \(count) ta qoldi"))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary).listRowBackground(Color.clear)
                    .accessibilityIdentifier("chats.restoring")
            case .partial(let count):
                VStack(alignment: .leading, spacing: 8) {
                    Text(sidText("Пока недоступно контактов — \(count). История сохранена на устройстве.",
                                 "\(count) contacts are unavailable. Local history is preserved.",
                                 "\(count) ta kontakt hozircha mavjud emas. Tarix qurilmada saqlandi."))
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Повторить подключение", "Reconnect", "Qayta ulanish")) {
                        guard let epoch = chat.candidateMessageEpoch else { return }
                        Task { await chat.retryContactRestore(requiredEpoch: epoch) }
                    }.buttonStyle(SpyderActionButtonStyle(.secondary)).accessibilityIdentifier("chats.restore.retry")
                }.listRowBackground(Color.clear)
            }
        }
    }

    private var inbox: some View {
        let index = Dictionary(chat.conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let contacts = filteredContacts(index)
        let hasPending = chat.contacts.contains { chat.nativeChatState[$0.id] == nil }
        return List {
            if !contactsOnly, chat.pathUnavailable || chat.recoveryFailed {
                VStack(alignment: .leading, spacing: 4) {
                    Label(chat.pathUnavailable
                        ? sidText("Нет подключения к сети", "No network connection", "Tarmoq aloqasi yo‘q")
                        : sidText("Связь прервана", "Connection interrupted", "Aloqa uzildi"),
                        systemImage: "wifi.exclamationmark")
                        .font(.subheadline.weight(.semibold))
                    Text(sidText("Показана история на устройстве. При подключении отправка сообщений из очереди продолжится.",
                                 "Showing local history. Queued messages will retry when connected.",
                                 "Qurilmadagi tarix ko‘rsatilgan. Ulanish tiklangach, navbatdagi xabarlar qayta yuboriladi."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Повторить подключение", "Reconnect", "Qayta ulanish")) {
                        guard let ticket = access.identityTicket, ready, phase == .active else { return }
                        Task { await chat.recoverConnection(for: ticket) }
                    }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                }.listRowBackground(Color.clear).accessibilityIdentifier("chats.offline")
            }
            incomingSection
            restorationNotice
            activeFilter
            if chat.inboxReadFailed {
                Button(sidText("Не все чаты загрузились. Повторить", "Some chats couldn’t load. Retry", "Ayrim chatlar yuklanmadi. Qayta urinish")) {
                    Task { await chat.refresh() }
                }.buttonStyle(SpyderActionButtonStyle(.secondary)).accessibilityIdentifier("chats.load.retry")
            } else if hasPending, contacts.isEmpty, chat.contactRecovery == .complete {
                ProgressView(sidText("Загружаем список…", "Loading list…", "Ro‘yxat yuklanmoqda…"))
                    .listRowBackground(Color.clear)
            }
            if let ticket = recoveryOwner(contacts, index: index) {
                SpyderChatRecoveryReminder(ticket: ticket) {
                    guard ready, phase == .active, isActive, access.identityTicket == ticket else { return }
                    recoveryRequest = RecoveryRequest(ticket: ticket)
                }.id(ticket).listRowBackground(Color.clear)
            }
            if contacts.isEmpty && !chat.inboxReadFailed && !hasPending && (!query.isEmpty || archived || unreadOnly || showHiddenContacts ||
                (chat.contactRecovery == .complete && (contactsOnly || chat.messageRequests.isEmpty))) {
                Section {
                    emptyInbox
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                        .listRowBackground(Color.clear)
                }
            }
            if !contactsOnly && !archived && !unreadOnly && query.isEmpty && chat.requestRefreshFailed {
                Button(sidText("Обновить запросы на переписку", "Refresh message requests", "Xabar so‘rovlarini yangilash")) {
                    Task { await chat.refresh() }
                }.buttonStyle(SpyderActionButtonStyle(.tertiary)).listRowBackground(Color.clear)
                    .accessibilityIdentifier("chats.requests.retry")
            }
            ForEach(contacts) { person in listRow(person, summary: index[person.id]) }
            historySection
        }.listStyle(.plain).scrollContentBackground(.hidden)
            .accessibilityIdentifier(contactsOnly ? "contacts.list" : "chats.list")
            .searchable(text: $query, prompt: Text(LocalizedStringKey(contactsOnly ? "Поиск контактов" : "Поиск в чатах")))
            .scrollDismissesKeyboard(.interactively)
            .animation(WalletTheme.Conversation.interaction(reduced: reduceMotion), value: filter)
            .refreshable { await chat.refresh(); if !query.isEmpty { searchRetry &+= 1 } }
    }
    private func startDirectory() {
        guard ready, isActive, phase == .active, !directory, path.isEmpty, recoveryRequest == nil, requestInbox == nil else { return }
        clearResume()
        routeOwner = chat.activePersonaID
        directoryInvite = nil
        directory = true
    }

    private var emptyInbox: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = contactsOnly ? "contacts.empty" : "chats.empty"
        return VStack(alignment: .leading, spacing: 12) {
            if !term.isEmpty {
                Text(contactsOnly ? sidText("Контакты не найдены", "No matching contacts", "Kontaktlar topilmadi")
                                  : sidText("Чаты не найдены", "No matching chats", "Chatlar topilmadi"))
                    .font(.headline)
                if SpyderCandidateDirectoryView.prefix(for: term) != nil || SpyderIdentityInvite.parse(term) != nil {
                    Button(sidText("Найти в Spyder", "Search Spyder", "Spyder’da qidirish"), action: startDirectory)
                        .buttonStyle(SpyderActionButtonStyle(.secondary))
                        .accessibilityIdentifier(id + ".search")
                }
                Button(sidText("Очистить поиск", "Clear search", "Qidiruvni tozalash")) { query = "" }
                    .buttonStyle(SpyderActionButtonStyle(.tertiary))
            } else if contactsOnly && showHiddenContacts {
                Text(sidText("Нет скрытых контактов", "No hidden contacts", "Yashirin kontaktlar yo‘q")).font(.headline)
                Button(sidText("Все контакты", "All contacts", "Barcha kontaktlar")) { filter = .all }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            } else if !contactsOnly && unreadOnly {
                Text(sidText("Нет непрочитанных чатов", "No unread chats", "O‘qilmagan chatlar yo‘q")).font(.headline)
                Button(sidText("Сбросить фильтр", "Clear filter", "Filtrni bekor qilish")) { filter = .all }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            } else if !contactsOnly && archived {
                Text(sidText("Архив пуст", "No archived chats", "Arxiv bo‘sh")).font(.headline)
                Button(sidText("Все чаты", "All chats", "Barcha chatlar")) { filter = .all }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            } else if !chat.contacts.isEmpty {
                let hidden = contactsOnly
                Button(hidden ? sidText("Показать скрытые контакты", "Show hidden contacts", "Yashirin kontaktlarni ko‘rsatish")
                              : sidText("Открыть архив", "Open archive", "Arxivni ochish")) {
                    filter = hidden ? .hidden : .archived
                }.buttonStyle(SpyderActionButtonStyle(.secondary))
            } else {
                VStack(spacing: 12) {
                    Image(systemName: contactsOnly ? "person.2" : "bubble.left.and.bubble.right")
                        .font(.largeTitle).foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
                    Text(contactsOnly ? sidText("Пока нет контактов", "No contacts yet", "Hozircha kontaktlar yo‘q")
                                      : sidText("Начни переписку", "Start a conversation", "Suhbat boshlang"))
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(sidText("Найди собеседника по имени .spyder или отсканируй его QR-код.",
                                 "Find someone by their .spyder name or scan their QR code.",
                                 "Suhbatdoshingizni .spyder nomi orqali toping yoki QR kodini skanerlang."))
                        .foregroundStyle(WalletTheme.secondary).fixedSize(horizontal: false, vertical: true)
                    Button(contactsOnly ? sidText("Найти контакт", "Find a contact", "Kontaktni topish")
                                        : sidText("Написать сообщение", "Write a message", "Xabar yozish"),
                           action: startDirectory)
                        .buttonStyle(SpyderActionButtonStyle()).padding(.top, 8)
                        .accessibilityIdentifier(id + ".compose")
                    if let owner = chat.activePersonaID, let invite = SpyderIdentityInvite(name: chat.myUsername, identity: owner) {
                        ShareLink(item: invite.url) {
                            Label(sidText("Поделиться своим ID", "Share my ID", "ID ni ulashish"), systemImage: "square.and.arrow.up")
                        }.buttonStyle(SpyderActionButtonStyle(.tertiary)).accessibilityIdentifier(id + ".share")
                    }
                }.multilineTextAlignment(.center).frame(maxWidth: 400)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            }
        }.foregroundStyle(WalletTheme.ink)
    }

    private func conversationRow(_ person: SpyderChatPerson, summary: SpyderConversationSummary?) -> some View {
        let state = chat.nativeChatState[person.id]
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                           : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        let name = person.username ?? person.name
        let blocked = state?.privacy?.blocked == true
        let count = SpyderInboxPolicy.visibleUnread(summary?.unread_count ?? 0, blocked: state?.privacy?.blocked)
        let previewLines = large ? 3 : 2
        return HStack(alignment: contactsOnly ? .center : .top, spacing: 12) {
            SpyderProfileAvatarView(motion: person.avatar?.motion ?? .quiet, accent: person.avatar?.color ?? .blue,
                diameter: 48, animate: false, seed: person.avatar?.seed ?? person.id)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(verbatim: name).font(.headline).foregroundStyle(WalletTheme.ink)
                        .lineLimit(large ? nil : 1).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if contactsOnly && state?.favorite_contact == true {
                            Image(systemName: "star.fill").accessibilityLabel("В избранных")
                        } else if !contactsOnly && state?.pinned == true {
                            Image(systemName: "pin.fill").accessibilityLabel("Закреплено")
                        }
                        if summary?.preferences.muted == true && !contactsOnly {
                            Image(systemName: "bell.slash.fill").accessibilityLabel(sidText("Без звука", "Muted", "Ovozsiz"))
                        }
                        if !contactsOnly, state?.privacy?.blocked == false, let timestamp = summary?.lastTimestamp {
                            Text(SpyderConversationClock.text(timestamp, locale: locale)).monospacedDigit()
                        }
                        if count > 0 {
                            Text(String(count)).font(.caption.weight(.semibold))
                                .foregroundStyle(WalletTheme.onInk).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(WalletTheme.ink, in: Capsule())
                                .accessibilityLabel(sidText("Непрочитанные", "Unread", "O‘qilmagan"))
                                .accessibilityValue(String(count))
                        }
                    }.font(.caption).foregroundStyle(WalletTheme.secondary)
                }
                if blocked {
                    Label(sidText("Заблокировано", "Blocked", "Bloklangan"), systemImage: "lock.fill")
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                } else if state?.privacy == nil {
                    Text(sidText("Статус недоступен", "Status unavailable", "Holat mavjud emas"))
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                } else if contactsOnly {
                    if summary?.online == true {
                        Text(sidText("В сети", "Online", "Onlayn")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    } else if !person.name.isEmpty && name != person.name && name != person.name + ".spyder" {
                        Text(verbatim: person.name).font(.subheadline).foregroundStyle(WalletTheme.secondary).lineLimit(large ? nil : 1)
                    }
                } else if let draft = state?.draft, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(sidText("Черновик", "Draft", "Qoralama")).foregroundStyle(WalletTheme.accentText).layoutPriority(1)
                        Text(verbatim: SpyderInboxPolicy.snippet(draft, term: "")).foregroundStyle(WalletTheme.secondary)
                    }.font(.subheadline).lineLimit(previewLines)
                } else if summary?.typing == true {
                    Text(sidText("Печатает…", "Typing…", "Yozmoqda…"))
                        .foregroundStyle(WalletTheme.secondary).font(.subheadline.weight(.medium))
                } else if let message = summary?.nativeLastMessage, message.verified {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if message.sender_id == chat.activePersonaID {
                            SpyderReceiptMark(state: .init(deliveredAt: message.delivered_at, readAt: message.read_at, queued: message.queued == true),
                                              accent: WalletTheme.secondary)
                        }
                        if message.hasAttachment == true { Image(systemName: "paperclip").accessibilityLabel(sidText("Вложение", "Attachment", "Ilova")) }
                        Text(verbatim: SpyderInboxPolicy.snippet(message.text, term: ""))
                            .font(.subheadline).lineLimit(previewLines)
                    }.foregroundStyle(WalletTheme.secondary)
                } else if summary != nil {
                    Text(sidText("Начать переписку", "Start a conversation", "Yozishmani boshlash"))
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary).lineLimit(previewLines)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.vertical, 3)
            .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private var unavailable: some View {
        SIDPage {
            Label("Spider Messenger", systemImage: "message").font(.title2.bold())
            if let ticket = access.identityTicket, SpiderGenesisPolicy.destination(pending: pendingAccount, deferred: deferredAccount, authorizedAccount: ticket.rootAccountID) == .localHome {
                Text(sidText("Чаты доступны после регистрации ID, устройства и имени в сети Spyder.", "Chats are available after ID, device and name registration on the Spyder network.", "Chat Spyder tarmog‘ida ID, qurilma va nom ro‘yxatdan o‘tgach ishlaydi."))
                    .foregroundStyle(WalletTheme.secondary)
                Button(sidText("Продолжить регистрацию", "Continue registration", "Ro‘yxatdan o‘tishni davom ettirish")) {
                    guard access.isCurrentIdentity(ticket, active: phase == .active), pendingAccount == ticket.rootAccountID else { return }
                    deferredAccount = ""
                }.buttonStyle(SpyderActionButtonStyle())
            } else if !SpyderMessengerCutoverPolicy.nativeLinked {
                Text(sidText("Эта сборка не поддерживает переписку.", "This build doesn’t support messaging.", "Bu versiyada xabar almashib bo‘lmaydi."))
                    .foregroundStyle(WalletTheme.secondary)
            } else if Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json") == nil {
                Text(sidText("В этой сборке нет настроек подключения к сети Spyder.", "This build has no Spyder network configuration.", "Bu versiyada Spyder tarmog‘iga ulanish sozlamalari yo‘q."))
                    .foregroundStyle(WalletTheme.secondary)
            } else if chat.candidateStarting {
                ProgressView(sidText("Подключаем чаты…", "Connecting chats…", "Chatlar ulanmoqda…"))
            } else if access.identityTicket != nil {
                Text(sidText("Не удалось подключить чаты. Проверь интернет и попробуй снова.", "Couldn’t connect to chats. Check your connection and try again.", "Chatlarga ulanib bo‘lmadi. Internetni tekshirib qayta urining."))
                    .foregroundStyle(WalletTheme.secondary)
                Button(sidText("Повторить подключение", "Reconnect", "Qayta ulanish")) { chat.requestCandidateRestart() }
                    .buttonStyle(SpyderActionButtonStyle())
                if let status = chat.serverStatus, !status.isEmpty {
                    DisclosureGroup(sidText("Подробнее", "Details", "Tafsilotlar")) {
                        Text(verbatim: status).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
            } else {
                Text(sidText("Проверь настройки аккаунта в Spider ID.", "Check your account settings in Spider ID.", "Spider ID hisob sozlamalarini tekshiring."))
                    .foregroundStyle(WalletTheme.secondary)
            }
        }
    }
    private func contact(_ person: SpyderChatPerson) -> WalletContact {
        WalletContact(id: person.id, name: person.username ?? person.name, handle: person.username ?? "", letter: String(person.name.prefix(1)), preview: "", time: "")
    }
    private func organize(_ peer: String, _ change: SpyderNativeWalletBackend.LocalChange) {
        guard ready, isActive, phase == .active, let epoch = chat.candidateMessageEpoch,
              chat.nativeChatState[peer] != nil, organizing.insert(peer).inserted else { return }
        Task { @MainActor in
            let saved = await chat.changeNativeState(peer: peer, change: change, requiredEpoch: epoch)
            guard chat.candidateMessageEpoch == epoch else { return }
            organizing.remove(peer)
            guard ready, isActive, phase == .active else { return }
            if saved { feedback &+= 1 } else { organizeFailure = true }
        }
    }
    private func consumeInvite() {
        guard contactsOnly, ready, isActive, phase == .active, let raw = incomingInvite?.wrappedValue else { return }
        incomingInvite?.wrappedValue = nil
        guard let invite = SpyderIdentityInvite.parse(raw), invite.identity != chat.activePersonaID else { return }
        clearResume(); path = []; pending = nil; routeOwner = chat.activePersonaID; directoryInvite = raw; directory = true
    }
    private func openPending() {
        directoryInvite = nil
        guard let next = pending else { return }; pending = nil
        if permits(next.id) {
            routeEpoch = chat.candidateMessageEpoch
            query = ""; filter = .all
            initialMessage = nil; path = [next]
        }
    }
    private func suspendRoute() {
        if directoryInvite != nil && directory && pending == nil { onInterruptedInvite?() }
        if isActive, access.unlocked, let owner = routeOwner, owner == access.identityTicket?.identityID, let peer = path.last?.id {
            resumeOwner = owner; resumePeer = peer
        }
        reset()
    }
    private func clearResume() { resumeOwner = nil; resumePeer = nil }
    private func consumeNotification() {
        guard !contactsOnly, isActive, ready, phase == .active, notificationOpen?.wrappedValue != nil else { return }
        notificationOpen?.wrappedValue = nil
        clearResume()
        reset()
    }
    private func restoreRoute() {
        if notificationOpen?.wrappedValue != nil { consumeNotification(); return }
        // SwiftUI may notify the child before the root handles a cold tap.
        // Do not reopen or mark a previously visible conversation as read.
        if !contactsOnly, SpyderInboxWake.pending.hasTap() { clearResume(); return }
        guard ready, isActive, phase == .active, path.isEmpty, !directory, let owner = resumeOwner, let peer = resumePeer else { return }
        guard owner == access.identityTicket?.identityID, owner == chat.activePersonaID else { clearResume(); return }
        guard let person = chat.contacts.first(where: { $0.id == peer }) else { return }
        routeOwner = owner
        guard permits(peer) else { clearResume(); return }
        clearResume(); routeEpoch = chat.candidateMessageEpoch; path = [contact(person)]
    }
    private func closeTransientViews() {
        requestInbox = nil
        recoveryRequest = nil
        pending = nil
        directory = false
        directoryInvite = nil
        query = ""
        runningQuery = nil
        globalMatches = [:]
        globalSearching = false
        searchIssue = false
        organizeFailure = false
    }
    private func reset() {
        closeTransientViews()
        routeOwner = nil
        routeEpoch = nil
        path = []
        filter = .all
        organizing.removeAll()
        initialMessage = nil
    }
}

@MainActor private struct SpyderChatRecoveryReminder: View {
    @Environment(\.isSearching) private var searching
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var access: WalletAccess
    @AppStorage private var confirmed: Bool
    @AppStorage private var dismissed: Bool
    let ticket: SpyderIdentitySessionTicket
    let open: () -> Void

    init(ticket: SpyderIdentitySessionTicket, open: @escaping () -> Void) {
        self.ticket = ticket
        self.open = open
        _confirmed = AppStorage(wrappedValue: false, SpiderGenesisPolicy.recoveryKey(account: ticket.rootAccountID))
        _dismissed = AppStorage(wrappedValue: false, "spyder.genesis.recoveryReminder.dismissed.v1." + ticket.identityID)
    }

    var body: some View {
        if !searching, !confirmed, !dismissed {
            HStack(spacing: 12) {
                Button(action: open) {
                    Label(sidText("Настроить восстановление ID", "Set up ID recovery", "ID ni tiklashni sozlash"), systemImage: "key.horizontal")
                        .font(.subheadline.weight(.medium)).foregroundStyle(WalletTheme.accentText)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.accessibilityIdentifier("chats.recovery.setup")
                Button {
                    guard access.isCurrentIdentity(ticket, active: phase == .active) else { return }
                    dismissed = true
                } label: {
                    Image(systemName: "xmark").foregroundStyle(WalletTheme.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(sidText("Скрыть напоминание о восстановлении", "Dismiss recovery reminder", "Tiklash eslatmasini yashirish"))
                .accessibilityIdentifier("chats.recovery.dismiss")
            }.buttonStyle(.plain)
        }
    }
}

/// Public identity links are hints. A user must choose a recipient, then the
/// native provider must verify the name, pinned identity and device binding.
@MainActor private struct SpyderCandidateDirectoryView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let owner: String?
    var initialInvite: String? = nil
    var initialQuery: String = ""
    let onOpen: (SpyderChatPerson) -> Void

    private struct Lookup: Equatable {
        let prefix: String
        let id = UUID()
    }
    @State private var epoch: Int?
    @State private var active = false
    @State private var query = ""
    @FocusState private var focused: Bool
    @State private var lookup: Lookup?
    @State private var matches: [SpyderChatPerson] = []
    @State private var noResults = false
    @State private var lookupFailed = false
    @State private var notice: String?
    @State private var selection: SpyderIdentityInvite?
    @State private var invitation: SpyderIdentityInvite?
    @State private var blocked: SpyderIdentityInvite?
    @State private var connection: Task<Void, Never>?
    @State private var attempt = UUID()
    @State private var photo: PhotosPickerItem?
    @State private var showScanner = false

    private var ownsDirectory: Bool {
        phase != .background && access.unlocked && access.sessionReady &&
        chat.isCandidateReady(for: access.identityTicket) && owner != nil &&
        owner == access.identityTicket?.identityID && owner == chat.activePersonaID &&
        (epoch == nil || epoch == chat.candidateMessageEpoch)
    }
    private var current: Bool { active && epoch != nil && ownsDirectory }
    private var busy: Bool { selection != nil || photo != nil }
    private var ownInvite: SpyderIdentityInvite? {
        guard ownsDirectory, let owner else { return nil }
        return SpyderIdentityInvite(name: chat.myUsername, identity: owner)
    }
    private var prompt: String {
        sidText("Имя .spyder или ссылка", ".spyder name or link", ".spyder nomi yoki havola")
    }
    fileprivate static func prefix(for input: String) -> String? {
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return try? SpyderMessengerCutoverPolicy.name(term.hasPrefix("@") ? String(term.dropFirst()) : term, prefix: true)
    }

    var body: some View {
        NavigationStack {
            List {
                if let invitation {
                    invitePreview(invitation)
                } else {
                    searchBox
                    if let notice { status(notice) }
                    searchContent
                    if query.isEmpty && selection == nil { inviteActions }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(WalletTheme.canvas)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(sidText("Новый чат", "New chat", "Yangi chat"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sidText("Закрыть", "Close", "Yopish")) { close() }
                        .accessibilityIdentifier("directory.close")
                }
            }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented: $showScanner) {
                SpyderContactCamera { raw in
                    guard showScanner else { return }
                    showScanner = false
                    if current, let raw { acceptHint(raw) }
                }
            }
            #endif
        }
        .alert(sidText("Переписка заблокирована", "Conversation blocked", "Suhbat bloklangan"),
               isPresented: Binding(get: { blocked != nil }, set: { if !$0 { blocked = nil } }), presenting: blocked) { target in
            Button(sidText("Открыть чат", "Open chat", "Chatni ochish")) { open(target, reviewingBlocked: true) }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        } message: { target in
            Text(sidText("Чат с \(target.name) появится в списке. Блокировка сохранится, пока ты не снимешь её в профиле.",
                         "The chat with \(target.name) will appear in your list. It stays blocked until you unblock it in the profile.",
                         "\(target.name) bilan chat ro‘yxatda ko‘rinadi. Uni profilda blokdan chiqarmaguningizcha bloklanganicha qoladi."))
        }
        .spyderNativeSheetChrome()
        .spyderConcealWhenInactive()
        .onAppear {
            guard epoch == nil, ownsDirectory, let ticket = chat.candidateMessageEpoch else { return }
            epoch = ticket
            active = phase == .active
            if let initialInvite { acceptHint(initialInvite) }
            else {
                let term = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.prefix(for: term) != nil || SpyderIdentityInvite.parse(term) != nil { edit(term) }
                if !voiceOver && invitation == nil { focused = true }
            }
        }
        .onChange(of: initialInvite) { _, raw in
            guard let raw, ownsDirectory else { return }
            stopWork()
            acceptHint(raw)
        }
        .onChange(of: phase) { _, value in
            active = value == .active
            if value == .background { close() }
            else if value == .inactive {
                focused = false
                if selection != nil {
                    cancelOpen()
                    notice = sidText("Проверка прервана. Выбери собеседника ещё раз.", "Verification paused. Select the person again.", "Tekshiruv to‘xtatildi. Suhbatdoshni qayta tanlang.")
                }
            }
        }
        .onChange(of: ownsDirectory) { _, value in if !value { close() } }
        .onDisappear { active = false; stopWork() }
        .task(id: active ? lookup : nil) {
            guard let lookup, current else { return }
            await search(lookup)
        }
        .task(id: active ? photo : nil) {
            guard let photo, current else { return }
            await readPhoto(photo)
        }
    }

    private var searchBox: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
            TextField(prompt, text: Binding(get: { query }, set: edit))
                .focused($focused).textInputAutocapitalization(.never).autocorrectionDisabled()
                .keyboardType(.asciiCapable).submitLabel(.search)
                .onSubmit { focused = false }
                .frame(minHeight: 48)
                .accessibilityLabel(prompt).accessibilityIdentifier("directory.query")
            if !query.isEmpty {
                Button {
                    edit("")
                    focused = !voiceOver
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(WalletTheme.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(sidText("Очистить поиск", "Clear search", "Qidiruvni tozalash"))
                    .accessibilityIdentifier("directory.clear")
            }
        }
        .disabled(busy)
        .padding(.leading, 12).padding(.trailing, 4)
        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 12, leading: WalletTheme.pageInset, bottom: 8, trailing: WalletTheme.pageInset))
        .listRowBackground(Color.clear)
    }

    @ViewBuilder private var searchContent: some View {
        if photo != nil {
            ProgressView(sidText("Читаем QR-код…", "Reading QR code…", "QR kod o‘qilmoqda…"))
        } else if lookup != nil {
            ProgressView(sidText("Ищем в Spyder…", "Searching Spyder…", "Spyder’da qidirilmoqda…"))
                .accessibilityIdentifier("directory.searching")
        } else if lookupFailed {
            Button(sidText("Повторить поиск", "Retry search", "Qayta qidirish")) { edit(query) }
                .buttonStyle(SpyderActionButtonStyle(.secondary))
                .accessibilityIdentifier("directory.retry")
        } else if noResults {
            status(sidText("Никого не нашли. Проверь имя или попроси собеседника поделиться ссылкой.",
                           "No matches. Check the name or ask the person to share a link.",
                           "Hech kim topilmadi. Nomni tekshiring yoki suhbatdoshingizdan havolani so‘rang."))
        } else {
            ForEach(matches) { person in
                if let username = person.username, let target = SpyderIdentityInvite(name: username, identity: person.id) {
                    Button {
                        guard matches.contains(person), invitation == nil else { return }
                        open(target)
                    } label: {
                        HStack(spacing: 12) {
                            SpyderProfileAvatarView(motion: .quiet, accent: .blue, diameter: 44, animate: false, seed: person.id)
                                .accessibilityHidden(true)
                            Text(verbatim: target.name).font(.headline)
                                .foregroundStyle(WalletTheme.ink).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if selection == target {
                                ProgressView().accessibilityLabel(checking)
                            } else {
                                Image(systemName: "message").foregroundStyle(WalletTheme.secondary)
                                    .accessibilityHidden(true)
                            }
                        }.frame(minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!current || busy)
                    .accessibilityHint(sidText("Проверить адресата и открыть чат", "Verify the recipient and open chat", "Qabul qiluvchini tekshirib, chatni ochish"))
                    .accessibilityIdentifier("directory.match." + target.name)
                    .listRowBackground(Color.clear)
                }
            }
        }
    }

    private func status(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(WalletTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .listRowSeparator(.hidden).listRowBackground(Color.clear)
            .accessibilityIdentifier("directory.notice")
            .onAppear {
                if current, voiceOver { UIAccessibility.post(notification: .announcement, argument: text) }
            }
    }

    private var checking: String {
        sidText("Проверяем адресата…", "Verifying recipient…", "Qabul qiluvchi tekshirilmoqda…")
    }

    private func invitePreview(_ target: SpyderIdentityInvite) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sidText("Приглашение", "Invitation", "Taklif"))
                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            Text(verbatim: target.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("directory.invitedName")
            Text(sidText("Перед открытием чата проверим имя и устройство. Сообщение отправишь сам.",
                         "We’ll verify the name and device before opening the chat. You decide when to send.",
                         "Chatni ochishdan oldin nom va qurilmani tekshiramiz. Xabarni o‘zingiz yuborasiz."))
                .foregroundStyle(WalletTheme.secondary)
            if let notice { status(notice) }
            Button { open(target) } label: {
                if selection == target {
                    HStack { ProgressView().tint(WalletTheme.contrast); Text(checking) }
                } else {
                    Text(sidText("Открыть чат", "Open chat", "Chatni ochish"))
                }
            }.buttonStyle(SpyderActionButtonStyle()).disabled(!current || busy)
                .accessibilityIdentifier("directory.confirm")
            Button(sidText("Найти другого собеседника", "Find someone else", "Boshqa suhbatdosh topish")) {
                cancelOpen()
                edit("")
                focused = !voiceOver
            }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                .accessibilityIdentifier("directory.changeRecipient")
        }.foregroundStyle(WalletTheme.ink).listRowSeparator(.hidden).listRowBackground(Color.clear)
    }

    @ViewBuilder private var inviteActions: some View {
        Section {
            #if !targetEnvironment(macCatalyst)
            if DataScannerViewController.isSupported {
                Button { focused = false; showScanner = true } label: {
                    Label(sidText("Сканировать QR-код", "Scan QR code", "QR kodni skanerlash"), systemImage: "qrcode.viewfinder")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("directory.scan")
            }
            #endif
            PhotosPicker(selection: $photo, matching: .images) {
                Label(sidText("QR-код из фото", "QR code from photo", "Suratdan QR kod"), systemImage: "photo")
                    .frame(minHeight: 44)
            }.accessibilityIdentifier("directory.photo")
            if let ownInvite {
                NavigationLink {
                    ScrollView {
                        VStack(spacing: 20) {
                            Text(verbatim: ownInvite.name).font(.title2.bold()).multilineTextAlignment(.center)
                            SpyderQRView(address: ownInvite.link, accessibilityTitle: LocalizedStringKey(sidText("QR-код приглашения Spyder", "Spyder invitation QR code", "Spyder taklif QR kodi")))
                                .frame(maxWidth: 280)
                            ShareLink(item: ownInvite.url) {
                                Label(sidText("Поделиться приглашением", "Share invitation", "Taklifni ulashish"), systemImage: "square.and.arrow.up")
                            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                                .accessibilityIdentifier("directory.share")
                        }.frame(maxWidth: 420).padding(WalletTheme.pageInset).frame(maxWidth: .infinity)
                    }.navigationTitle(myQR).navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label(myQR, systemImage: "qrcode").frame(minHeight: 44)
                }.accessibilityIdentifier("directory.myQR")
            }
        }.foregroundStyle(WalletTheme.ink).listRowBackground(Color.clear).disabled(busy || !current)
    }
    private var myQR: String { sidText("Мой QR-код", "My QR code", "Mening QR kodim") }

    private func edit(_ value: String) {
        guard !busy else { return }
        lookup = nil
        matches = []
        noResults = false
        lookupFailed = false
        invitation = nil
        notice = nil
        guard value.utf8.count <= 256 else {
            query = ""
            notice = sidText("Слишком длинный ввод. Проверь имя или ссылку.", "That’s too long. Check the name or link.", "Matn juda uzun. Nom yoki havolani tekshiring.")
            return
        }
        query = value
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        if term.contains(":") || term.contains("/") {
            acceptHint(term)
            return
        }
        guard let prefix = Self.prefix(for: term) else {
            notice = sidText("Введи хотя бы два символа имени. Используй латинские буквы, цифры и дефисы.",
                             "Enter at least two characters. Use Latin letters, digits and hyphens.",
                             "Kamida ikkita belgi kiriting. Lotin harflari, raqamlar va defisdan foydalaning.")
            return
        }
        lookup = Lookup(prefix: prefix)
    }

    private func search(_ request: Lookup) async {
        guard let epoch else { return }
        do {
            try await Task.sleep(for: .milliseconds(200))
            guard current, lookup == request, !Task.isCancelled else { return }
            let found = try await chat.searchCandidateDirectory(prefix: request.prefix, requiredEpoch: epoch)
            guard current, lookup == request, !Task.isCancelled else { return }
            let exact = request.prefix + ".spyder"
            let people = found.filter { person in
                guard person.id != owner, let name = person.username,
                      let candidate = SpyderIdentityInvite(name: name, identity: person.id) else { return false }
                return candidate.name == name && name.hasPrefix(request.prefix)
            }
            matches = people.filter { $0.username == exact }
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasSuffix(".spyder") {
                matches += people.filter { $0.username != exact }
            }
            lookup = nil
            noResults = matches.isEmpty
            if voiceOver, let top = matches.first?.username {
                UIAccessibility.post(notification: .announcement, argument: top)
            }
        } catch {
            guard current, lookup == request, !Task.isCancelled else { return }
            lookup = nil
            lookupFailed = true
            notice = sidText("Не удалось проверить имена. Проверь подключение и повтори поиск.",
                             "Couldn't check names. Check your connection and try again.",
                             "Nomlar tekshirilmadi. Ulanishni tekshirib, qayta qidiring.")
        }
    }

    private func acceptHint(_ raw: String) {
        guard ownsDirectory, !busy else { return }
        edit("")
        guard let hint = SpyderIdentityInvite.parse(raw) else {
            notice = sidText("Приглашение не распознано. Попроси новую ссылку или введи имя.",
                             "Invalid invitation. Ask for a new link or enter a name.",
                             "Taklif aniqlanmadi. Yangi havola so‘rang yoki nomni kiriting.")
            return
        }
        guard hint.identity != owner else {
            notice = sidText("Это твой ID. Введи имя собеседника.", "That's your ID. Enter someone else’s name.", "Bu sizning ID ingiz. Suhbatdosh nomini kiriting.")
            return
        }
        focused = false
        invitation = hint
    }

    private func open(_ target: SpyderIdentityInvite, reviewingBlocked: Bool = false) {
        guard current, let epoch, !busy, target.identity != owner else { return }
        focused = false
        notice = nil
        selection = target
        let token = UUID()
        attempt = token
        connection = Task { @MainActor in
            defer { if attempt == token { connection = nil; selection = nil } }
            do {
                let person = try await chat.openCandidateChat(name: target.name, expectedIdentity: target.identity, requiredEpoch: epoch, reviewingBlocked: reviewingBlocked)
                guard !Task.isCancelled, attempt == token, current else { return }
                guard person.id == target.identity, person.username == target.name,
                      chat.contacts.contains(where: { $0.id == target.identity }) else {
                    throw SpyderFirstMessageError.identityChanged
                }
                onOpen(person)
            } catch {
                guard !Task.isCancelled, attempt == token, current else { return }
                switch error {
                case SpyderFirstMessageError.capacity:
                    notice = sidText("Достигнут лимит контактов на этом устройстве. Существующие чаты сохранены.",
                                     "This device reached its contact limit. Your existing chats are safe.",
                                     "Bu qurilmada kontaktlar limitiga yetildi. Mavjud chatlar saqlangan.")
                case SpyderFirstMessageError.identityChanged:
                    notice = sidText("Имя и ID не совпадают. Уточни имя или запроси новую ссылку.",
                                     "The name and ID don’t match. Check the name or ask for a new link.",
                                     "Nom va ID mos emas. Nomni tekshiring yoki yangi havola so‘rang.")
                case SpyderFirstMessageError.pendingRequest:
                    notice = sidText("Этот человек уже написал тебе. Открой «Запросы» в чатах, чтобы ответить.",
                                     "They’ve already messaged you. Open Requests in Chats to reply.",
                                     "U sizga allaqachon yozgan. Javob berish uchun Chatlardagi So‘rovlarni oching.")
                case SpyderFirstMessageError.blocked:
                    blocked = target
                default:
                    notice = sidText("Не удалось проверить адресата. Проверь подключение и выбери его снова.",
                                     "Couldn’t verify the recipient. Check your connection and select them again.",
                                     "Qabul qiluvchi tasdiqlanmadi. Ulanishni tekshirib, qayta tanlang.")
                }
            }
        }
    }

    private func cancelOpen() {
        attempt = UUID()
        connection?.cancel()
        connection = nil
        selection = nil
    }
    private func stopWork() {
        cancelOpen()
        lookup = nil
        matches = []
        photo = nil
        showScanner = false
        invitation = nil
        query = ""
    }
    private func close() {
        active = false
        stopWork()
        dismiss()
    }

    private func readPhoto(_ item: PhotosPickerItem) async {
        notice = nil
        focused = false
        do {
            guard let result = try await item.loadTransferable(type: SpyderInvitationPhoto.self) else {
                throw SpyderFirstMessageError.invalidRequest
            }
            guard current, !Task.isCancelled, photo == item else { return }
            photo = nil
            acceptHint(result.payload)
        } catch {
            guard current, !Task.isCancelled, photo == item else { return }
            photo = nil
            notice = sidText("Выбери фото с одним QR-кодом Spyder до 20 МБ и 64 Мп или вставь ссылку.",
                             "Choose a photo with one Spyder QR code (up to 20 MB and 64 MP), or paste a link.",
                             "Bitta Spyder QR kodi bor suratni tanlang (20 MB va 64 MP gacha) yoki havolani kiriting.")
        }
    }
}

/// The provider owns this URL. Read it inside the import callback and retain
/// only the QR payload, with no copy of the image in the app's temporary files.
private struct SpyderInvitationPhoto: Transferable, Sendable {
    let payload: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let payload = try await SpyderInvitationPhotoReader.shared.scan(received.file)
            return Self(payload: payload)
        }
    }
}

/// Keep Image I/O and Vision off the main actor and process one image at a time.
private actor SpyderInvitationPhotoReader {
    static let shared = SpyderInvitationPhotoReader()

    func scan(_ url: URL) throws -> String {
        try Task.checkCancellation()
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0, size <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height else {
            throw SpyderFirstMessageError.invalidRequest
        }
        try Task.checkCancellation()
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2048]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SpyderFirstMessageError.invalidRequest
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try Task.checkCancellation()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        guard let codes = request.results, codes.count == 1, let raw = codes.first?.payloadStringValue,
              raw.utf8.count <= 256 else {
            throw SpyderFirstMessageError.invalidRequest
        }
        return raw
    }
}

#if !targetEnvironment(macCatalyst)
@MainActor private struct SpyderContactCamera: View {
    @Environment(\.scenePhase) private var phase
    @State private var waiting = true
    @State private var permitted = false
    let finish: (String?) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if waiting {
                    ProgressView(sidText("Проверяем доступ к камере…", "Checking camera access…", "Kameraga ruxsat tekshirilmoqda…"))
                } else if permitted && DataScannerViewController.isAvailable {
                    SpyderContactScanner { raw in
                        if raw.isEmpty { permitted = false }
                        else if phase == .active { finish(raw) }
                    }
                    .safeAreaInset(edge: .bottom) {
                        Text(sidText("Коснись QR-кода собеседника", "Tap the person’s QR code", "Suhbatdosh QR kodiga teging"))
                            .font(.headline).multilineTextAlignment(.center)
                            .padding().frame(maxWidth: .infinity).background(.regularMaterial)
                    }
                } else {
                    ContentUnavailableView {
                        Label(sidText("Камера недоступна", "Camera unavailable", "Kamera mavjud emas"), systemImage: "camera")
                    } description: {
                        Text(sidText("Разреши доступ к камере в Настройках или вернись и выбери QR-код из фото.",
                                     "Allow camera access in Settings or go back and choose a photo of the QR code.",
                                     "Sozlamalarda kameraga ruxsat bering yoki ortga qaytib, QR kodli suratni tanlang."))
                    }
                }
            }
            .navigationTitle(sidText("Сканирование", "Scan QR code", "QR kodni skanerlash"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sidText("Закрыть", "Close", "Yopish")) { finish(nil) }
                }
            }
        }
        .spyderConcealWhenInactive()
        .task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            permitted = granted
            waiting = false
        }
    }
}

@MainActor private struct SpyderContactScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onCode) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() } catch { context.coordinator.fail() }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { controller.stopScanning() }
    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        var finished = false
        init(_ onCode: @escaping (String) -> Void) { self.onCode = onCode }
        func fail() { guard !finished else { return }; finished = true; Task { @MainActor in onCode("") } }
        func dataScanner(_ dataScanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard !finished, case .barcode(let code) = item, let raw = code.payloadStringValue else { return }
            finished = true; dataScanner.stopScanning(); onCode(raw)
        }
        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { fail() }
    }
}
#endif
