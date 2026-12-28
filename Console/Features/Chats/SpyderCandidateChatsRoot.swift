import SwiftUI
import UIKit
import PhotosUI
import Vision
#if !targetEnvironment(macCatalyst)
import VisionKit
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
    var incomingInvite: Binding<String?>? = nil
    var onRootAvailability: ((Bool) -> Void)? = nil
    @State private var path: [WalletContact] = []
    @State private var directory = false
    @State private var directoryInvite: String?
    @State private var routeOwner: String?
    @State private var pending: WalletContact?
    @State private var query = ""
    @State private var archived = false
    @State private var unreadOnly = false
    @State private var showHiddenContacts = false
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
    private func filteredContacts(_ index: [String: SpyderConversationSummary]) -> [SpyderChatPerson] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return chat.contacts.filter { person in
            let state = chat.nativeChatState[person.id]
            let matches = term.isEmpty || person.name.localizedCaseInsensitiveContains(term) || (person.username ?? "").localizedCaseInsensitiveContains(term)
            let unread = (index[person.id]?.unread_count ?? 0) > 0
            return matches && (contactsOnly ? ((state?.hidden_contact == true) == showHiddenContacts) : ((state?.archived == true) == archived && (!unreadOnly || unread)))
        }.sorted { left, right in
            let lp = chat.nativeChatState[left.id]?.pinned == true, rp = chat.nativeChatState[right.id]?.pinned == true
            if !contactsOnly && lp != rp { return lp }
            if contactsOnly {
                let lf = chat.nativeChatState[left.id]?.favorite_contact == true, rf = chat.nativeChatState[right.id]?.favorite_contact == true
                if lf != rf { return lf }
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            }
            let l = index[left.id]?.lastTimestamp ?? ""
            let r = index[right.id]?.lastTimestamp ?? ""
            return l == r ? left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending : l > r
        }
    }
    private func retainsInactiveRoute(_ peer: String) -> Bool {
        phase == .inactive && SpyderMessengerSessionPolicy.permits(candidate: chat.usesCandidateEvents,
            ready: ready, active: isActive, owner: routeOwner, current: chat.activePersonaID,
            peer: peer, knownPeers: Set(chat.contacts.map(\.id)))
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
                if ready {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { routeOwner = chat.activePersonaID; directoryInvite = nil; directory = true } label: {
                            Image(systemName: "square.and.pencil").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Новый чат").accessibilityIdentifier("chats.new")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { SpyderRootMark() }
            }
            .navigationDestination(for: WalletContact.self) { contact in
                if permits(contact.id) || retainsInactiveRoute(contact.id) {
                    ChatDetailView(contact: contact, onBack: { if !path.isEmpty { path.removeLast() } }, initialMessageID: initialMessage, runtimeEpoch: chat.candidateMessageEpoch, readingPositions: readingPositions)
                        .id(chat.candidateMessageEpoch)
                        .environment(\.spyderChatSectionActive, isActive && !directory)
                        .toolbar(.hidden, for: .tabBar)
                } else {
                    ContentUnavailableView("Чат недоступен", systemImage: "lock.shield")
                }
            }
        }
        .sheet(isPresented: $directory, onDismiss: openPending) {
            SpyderCandidateDirectoryView(owner: routeOwner, initialInvite: directoryInvite) { person in
                guard permits(person.id) else { return }
                pending = contact(person); directory = false
            }
        }
        .task(id: "\(query)-\(ready)-\(isActive)-\(phase == .active)-\(path.isEmpty)") {
            globalMatches = [:]; globalSearching = false
            guard !contactsOnly, ready, isActive, phase == .active, path.isEmpty, query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return }
            globalSearching = true
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let result = await chat.searchNativeHistory(query)
            guard !Task.isCancelled, ready, isActive, phase == .active else { return }
            globalMatches = result; globalSearching = false
        }
        .onAppear { onRootAvailability?(path.isEmpty && !directory); consumeInvite() }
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
        .onChange(of: chat.candidateMessageEpoch) { _, _ in readingPositions.reset() }
        .onChange(of: access.identitySessionEpoch) { _, _ in
            readingPositions.reset()
            // Resume only the same canonical owner after a background pause.
            // Never carry a directory/search sheet into a different session.
            suspendRoute()
            if resumeOwner != access.identityTicket?.identityID { clearResume() }
        }
        .onChange(of: access.unlocked) { _, value in if !value { clearResume(); reset() } }
        .onChange(of: isActive) { _, value in if !value { clearResume(); reset() } else { consumeInvite() } }
        .onDisappear { clearResume(); reset(); onRootAvailability?(false) }
    }
    private var inbox: some View {
        let index = Dictionary(chat.conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let contacts = filteredContacts(index)
        return List {
            if contactsOnly {
                Section {
                    Picker("Контакты", selection: $showHiddenContacts) {
                        Text("Все контакты").tag(false); Text("Скрытые контакты").tag(true)
                    }.pickerStyle(.segmented)
                } footer: { if showHiddenContacts { Text("Скрытие контакта не удаляет переписку и не блокирует сообщения.") } }
                .listRowBackground(Color.clear)
            }
            if !contactsOnly {
                Section {
                    Picker("Чаты", selection: $archived) { Text("Все чаты").tag(false); Text("Архив").tag(true) }.pickerStyle(.segmented)
                    Toggle("Только непрочитанные", isOn: $unreadOnly)
                }.listRowBackground(Color.clear)
            }
            if contacts.isEmpty {
                Section {
                    emptyInbox
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(contacts) { person in
                Button {
                    routeOwner = chat.activePersonaID
                    guard permits(person.id) else { return }
                    initialMessage = nil; path.append(contact(person))
                } label: {
                    conversationRow(person, summary: index[person.id])
                }.buttonStyle(.plain).listRowBackground(Color.clear)
                .accessibilityIdentifier(contactsOnly ? "contacts.row" : "chats.row")
                .contextMenu {
                    if contactsOnly {
                        Button { organize(person.id, .favoriteContact(chat.nativeChatState[person.id]?.favorite_contact != true)) } label: {
                            Label(chat.nativeChatState[person.id]?.favorite_contact == true ? "Убрать из избранных" : "В избранные", systemImage: "star")
                        }.disabled(chat.nativeChatState[person.id] == nil)
                        Button { organize(person.id, .hideContact(chat.nativeChatState[person.id]?.hidden_contact != true)) } label: {
                            Label(chat.nativeChatState[person.id]?.hidden_contact == true ? "Вернуть контакт" : "Скрыть контакт", systemImage: "person.crop.circle.badge.minus")
                        }.disabled(chat.nativeChatState[person.id] == nil)
                    }
                    if !contactsOnly {
                        Button { organize(person.id, .pin(chat.nativeChatState[person.id]?.pinned != true)) } label: { Label(chat.nativeChatState[person.id]?.pinned == true ? "Открепить чат" : "Закрепить чат", systemImage: "pin") }
                        Button { organize(person.id, .archive(chat.nativeChatState[person.id]?.archived != true)) } label: { Label(chat.nativeChatState[person.id]?.archived == true ? "Вернуть из архива" : "В архив", systemImage: "archivebox") }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if !contactsOnly { Button { organize(person.id, .archive(chat.nativeChatState[person.id]?.archived != true)) } label: { Label(chat.nativeChatState[person.id]?.archived == true ? "Вернуть" : "В архив", systemImage: "archivebox") }.tint(.gray) }
                }
            }
            if !contactsOnly && query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 {
                Section {
                    if globalSearching { ProgressView("Ищем в локальной истории…") }
                    else if globalMatches.isEmpty { Text("Сообщения не найдены").foregroundStyle(WalletTheme.secondary) }
                    ForEach(chat.contacts.filter { globalMatches[$0.id] != nil }) { person in
                        ForEach(globalMatches[person.id] ?? []) { message in
                            Button {
                                routeOwner = chat.activePersonaID; guard permits(person.id) else { return }
                                initialMessage = message.id; path = [contact(person)]
                            } label: { VStack(alignment: .leading, spacing: 4) { Text(person.username ?? person.name).font(.caption.bold()); Text(message.text).lineLimit(2) }.foregroundStyle(WalletTheme.ink).frame(minHeight: 44) }.buttonStyle(.plain)
                        }
                    }
                } header: { Text("Сообщения") } footer: { Text("Поиск по доступной локальной истории. Более ранние сообщения можно загрузить в чате.") }
            }
        }.listStyle(.plain).scrollContentBackground(.hidden)
            .accessibilityIdentifier(contactsOnly ? "contacts.list" : "chats.list")
            .searchable(text: $query, prompt: Text(LocalizedStringKey(contactsOnly ? "Поиск контактов" : "Поиск в чатах")))
            .refreshable { await chat.refresh() }
    }
    private var emptyInbox: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(LocalizedStringKey(contactsOnly ? "Контакты не найдены" : "Переписки не найдены")).font(.headline)
                Button(sidText("Очистить поиск", "Clear search", "Qidiruvni tozalash")) { query = "" }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            } else if contactsOnly && showHiddenContacts {
                Text("Нет скрытых контактов").font(.headline)
            } else if !contactsOnly && unreadOnly {
                Text(sidText("Нет непрочитанных чатов", "No unread chats", "O‘qilmagan chatlar yo‘q")).font(.headline)
                Button(sidText("Сбросить фильтр", "Clear filter", "Filtrni bekor qilish")) { unreadOnly = false }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            } else if !contactsOnly && archived {
                Text("Архив пуст").font(.headline)
                Button("Все чаты") { archived = false }.buttonStyle(SpyderActionButtonStyle(.secondary))
            } else {
                Text(LocalizedStringKey(contactsOnly ? "Пока нет контактов" : "Пока нет переписок")).font(.headline)
                Text("Найди собеседника по имени .spyder.").font(.subheadline).foregroundStyle(WalletTheme.secondary)
                Button("Новый чат") { routeOwner = chat.activePersonaID; directoryInvite = nil; directory = true }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
            }
        }
    }

    private func conversationRow(_ person: SpyderChatPerson, summary: SpyderConversationSummary?) -> some View {
        let state = chat.nativeChatState[person.id]
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                           : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        let name = person.username ?? person.name
        return HStack(alignment: .top, spacing: 12) {
            SpyderProfileAvatarView(motion: person.avatar?.motion ?? .quiet, accent: person.avatar?.color ?? .blue,
                diameter: 48, animate: false, seed: person.avatar?.seed ?? person.id)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(name).font(.headline).foregroundStyle(WalletTheme.ink)
                        .lineLimit(large ? nil : 1).frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        if contactsOnly && state?.favorite_contact == true {
                            Image(systemName: "star.fill").accessibilityLabel("В избранных")
                        } else if !contactsOnly && state?.pinned == true {
                            Image(systemName: "pin.fill").accessibilityLabel("Закреплено")
                        }
                        if !contactsOnly, let timestamp = summary?.lastTimestamp {
                            Text(SpyderConversationClock.text(timestamp)).monospacedDigit()
                        }
                        if let count = summary?.unread_count, count > 0 {
                            Text(String(count)).font(.caption.weight(.semibold))
                                .foregroundStyle(WalletTheme.onInk).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(WalletTheme.ink, in: Capsule())
                                .accessibilityLabel(sidText("Непрочитанные", "Unread", "O‘qilmagan"))
                                .accessibilityValue(String(count))
                        }
                    }.font(.caption).foregroundStyle(WalletTheme.secondary)
                }
                if contactsOnly {
                    if !person.name.isEmpty && person.name != name {
                        Text(person.name).font(.subheadline).foregroundStyle(WalletTheme.secondary).lineLimit(large ? nil : 1)
                    }
                } else if let draft = state?.draft, !draft.isEmpty {
                    Text("Черновик: \(draft)").foregroundStyle(WalletTheme.accentText).font(.subheadline).lineLimit(large ? 3 : 1)
                } else {
                    Text(chat.conversationPreviews[person.id] ?? String(localized: "Начать переписку", locale: locale))
                        .font(.subheadline).foregroundStyle(WalletTheme.secondary).lineLimit(large ? 3 : 2)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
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
                Text(SpyderMessengerCutoverPolicy.Failure.nativeNotLinked.localizedDescription)
                    .foregroundStyle(WalletTheme.secondary)
                Text("Старый сервер сообщений отключён. Нужна сборка с Rust-движком.")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            } else if Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json") == nil {
                Text("Сетевой профиль Spyder Messenger не включён в сборку.")
                    .foregroundStyle(WalletTheme.secondary)
                Text("Для подключения необходима проверенная конфигурация сети Spyder.")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            } else if chat.candidateStarting { ProgressView("Проверяем Spyder ID и подключаем движок…") }
            else {
                Text(chat.serverStatus ?? "Для подключения нужен зарегистрированный Spyder ID, доверенное устройство и подтверждённое имя .spyder.")
                    .foregroundStyle(WalletTheme.secondary)
                if access.identityTicket != nil {
                    Button("Повторить подключение") { chat.requestCandidateRestart() }
                        .buttonStyle(SpyderActionButtonStyle())
                } else { Text("Проверьте настройки аккаунта во вкладке Spyder ID.").font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }
        }
    }
    private func contact(_ person: SpyderChatPerson) -> WalletContact {
        WalletContact(id: person.id, name: person.username ?? person.name, handle: person.username ?? "", letter: String(person.name.prefix(1)), preview: "", time: "")
    }
    private func organize(_ peer: String, _ change: SpyderNativeWalletBackend.LocalChange) {
        guard ready, isActive, phase == .active, let epoch = chat.candidateMessageEpoch else { return }
        Task { _ = await chat.changeNativeState(peer: peer, change: change, requiredEpoch: epoch) }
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
        if permits(next.id) { initialMessage = nil; path = [next] }
    }
    private func suspendRoute() {
        if isActive, access.unlocked, let owner = routeOwner, owner == access.identityTicket?.identityID, let peer = path.last?.id {
            resumeOwner = owner; resumePeer = peer
        }
        reset()
    }
    private func clearResume() { resumeOwner = nil; resumePeer = nil }
    private func restoreRoute() {
        guard ready, isActive, phase == .active, path.isEmpty, !directory, let owner = resumeOwner, let peer = resumePeer else { return }
        guard owner == access.identityTicket?.identityID, owner == chat.activePersonaID else { clearResume(); return }
        guard let person = chat.contacts.first(where: { $0.id == peer }) else { return }
        routeOwner = owner
        guard permits(peer) else { clearResume(); return }
        clearResume(); path = [contact(person)]
    }
    private func reset() { pending = nil; routeOwner = nil; path = []; directory = false; directoryInvite = nil; showHiddenContacts = false; query = ""; initialMessage = nil; globalMatches = [:]; globalSearching = false }
}

/// Public identity links are hints; native name resolution and binding validation
/// remain mandatory. No legacy invitation service is used.
@MainActor private struct SpyderCandidateDirectoryView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let owner: String?
    var initialInvite: String? = nil
    let onOpen: (SpyderChatPerson) -> Void
    @State private var query = ""
    @State private var busy = false
    @State private var notice: String?
    @State private var connection: Task<Void, Never>?
    @State private var invitation: SpyderIdentityInvite?
    @State private var pasted = ""
    @State private var photo: PhotosPickerItem?
    @State private var showScanner = false
    @State private var showMyQR = false
    private var ownInvite: SpyderIdentityInvite? {
        guard current, let owner else { return nil }; return .init(name: chat.myUsername, identity: owner)
    }
    private var current: Bool { phase == .active && ownsDirectory }
    private var ownsDirectory: Bool { phase != .background && access.unlocked && access.sessionReady && chat.isCandidateReady(for: access.identityTicket) && owner != nil && owner == access.identityTicket?.identityID && owner == chat.activePersonaID }
    var body: some View {
        NavigationStack {
            List {
                if let ownInvite {
                    Section {
                        Button { showMyQR = true } label: { Label("Мой QR-код", systemImage: "qrcode") }
                        ShareLink(item: ownInvite.url) { Label("Поделиться приглашением", systemImage: "square.and.arrow.up") }
                    }
                }
                Section {
                    TextField("Ссылка Spider", text: $pasted).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                    Button("Проверить приглашение") { acceptHint(pasted) }.disabled(busy || pasted.isEmpty)
                    PhotosPicker(selection: $photo, matching: .images) { Label("QR-код из фотографии", systemImage: "photo") }.disabled(busy)
                    #if !targetEnvironment(macCatalyst)
                    if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                        Button { showScanner = true } label: { Label("Сканировать QR-код", systemImage: "qrcode.viewfinder") }.disabled(busy)
                    }
                    #endif
                    if let invitation {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(invitation.name).font(.headline)
                            Text("Приглашение не подтверждено. Проверим владельца имени и устройство перед подключением.").font(.footnote).foregroundStyle(WalletTheme.secondary)
                            Button("Подключить контакт") { connectHint(invitation) }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || !current)
                            Button("Отмена") { self.invitation = nil }.disabled(busy)
                        }
                    }
                }
                Section {
                    TextField("Имя .spyder", text: $query).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(busy)
                    if chat.searching { ProgressView("Проверяем реестр…") }
                    if busy { ProgressView("Устанавливаем защищённую сессию…") }
                    if let notice { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
                    ForEach(chat.searchResults) { person in
                        Button { connect(person) } label: {
                            HStack {
                                Text(person.username ?? person.name).foregroundStyle(WalletTheme.ink)
                                Spacer(); Image(systemName: "message")
                            }.frame(minHeight: 44)
                        }.disabled(busy || !current || invitation != nil)
                    }
                    if !chat.searching && !busy && notice == nil && query.count >= 2 && chat.searchResults.isEmpty {
                        Text("Нет результатов в проверенном состоянии реестра. Уточните имя или повторите поиск.").font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                } footer: { Text("Поиск выполняется по имени, подтверждённому сетью Spyder. Регистрация имени доступна во вкладке Spyder ID.") }
            }
            .navigationTitle("Новый чат").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .sheet(isPresented: $showMyQR) {
                if let ownInvite {
                    ScrollView { VStack(spacing: 20) {
                        Text(ownInvite.name).font(.title2.bold())
                        SpyderQRView(address: ownInvite.link, accessibilityTitle: "QR-код приглашения Spider").frame(maxWidth: 280)
                        ShareLink(item: ownInvite.url) { Label("Поделиться приглашением", systemImage: "square.and.arrow.up") }
                        Button("Закрыть") { showMyQR = false }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    }.padding(24) }.spyderConcealWhenInactive().presentationDragIndicator(.visible)
                }
            }
            #if !targetEnvironment(macCatalyst)
            .sheet(isPresented: $showScanner) {
                SpyderContactScanner { raw in showScanner = false; acceptHint(raw) }
                    .overlay(alignment: .topTrailing) { Button("Закрыть") { showScanner = false }.padding().background(.regularMaterial, in: Capsule()).padding() }
            }
            #endif
            .task(id: photo) {
                guard let item = photo, current else { return }
                defer { if photo == item { photo = nil } }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self), data.count <= 20 * 1024 * 1024, current, !Task.isCancelled else { return }
                    let links = try await Self.scannedInvites(data)
                    guard current, !Task.isCancelled else { return }
                    if links.count == 1, let raw = links.first { acceptHint(raw) }
                    else { notice = sidText("На фотографии должен быть один QR-код Spider.", "The photo must contain one Spider QR code.") }
                } catch { if current, !Task.isCancelled { notice = sidText("Не удалось прочитать QR-код.", "Could not read QR code.") } }
            }
            .onAppear { if let initialInvite { acceptHint(initialInvite) } }
            .onChange(of: initialInvite) { _, value in if let value { acceptHint(value) } }
            .task(id: query) {
                guard current else { return }; if !query.isEmpty { notice = nil }
                // Clear old results immediately, then debounce the new lookup.
                chat.clearCandidateSearch()
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard current, !Task.isCancelled else { return }
                await chat.searchUsers(query)
                if current, !Task.isCancelled, let error = chat.errorMessage { notice = error; chat.errorMessage = nil }
            }
            .spyderConcealWhenInactive()
            .onChange(of: ownsDirectory) { _, value in if !value { connection?.cancel(); showScanner = false; showMyQR = false; invitation = nil; dismiss() } }
            .onDisappear { connection?.cancel(); chat.clearCandidateSearch() }
        }.spyderNativeSheetChrome()
    }
    private nonisolated static func scannedInvites(_ data: Data) async throws -> Set<String> {
        try Task.checkCancellation()
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(data: data).perform([request])
        return Set((request.results ?? []).compactMap(\.payloadStringValue).compactMap { SpyderIdentityInvite.parse($0)?.link })
    }
    private func acceptHint(_ raw: String) {
        guard current, !busy else { return }
        invitation = nil; notice = nil
        guard let parsed = SpyderIdentityInvite.parse(raw), parsed.identity != owner else {
            notice = sidText("Недопустимое или собственное приглашение Spider.", "Invalid or own Spider invitation."); return
        }
        invitation = parsed
    }
    private func connectHint(_ hint: SpyderIdentityInvite) {
        guard current, !busy, hint.identity != owner else { return }
        // Even existing contacts must revalidate a link's current name ownership.
        busy = true; notice = nil
        connection = Task {
            defer { busy = false }
            let ok = await chat.inviteUsername(hint.name, expectedIdentity: hint.identity)
            guard current, !Task.isCancelled else { return }
            if ok, let person = chat.contacts.first(where: { $0.id == hint.identity }) { invitation = nil; onOpen(person) }
            else { notice = chat.errorMessage ?? sidText("Не удалось подтвердить приглашение.", "Could not verify invitation."); chat.errorMessage = nil }
        }
    }
    private func connect(_ person: SpyderChatPerson) {
        guard current, !busy, invitation == nil, let name = person.username else { return }
        busy = true; notice = nil
        connection = Task {
            defer { busy = false }
            let ok = await chat.inviteUsername(name, expectedIdentity: person.id)
            guard current, !Task.isCancelled else { return }
            if ok, let connected = chat.contacts.first(where: { $0.id == person.id }) { onOpen(connected) }
            else { notice = chat.errorMessage ?? "Не удалось установить защищённую сессию."; chat.errorMessage = nil }
        }
    }
}

#if !targetEnvironment(macCatalyst)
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
