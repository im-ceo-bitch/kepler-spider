import SwiftUI
import UIKit

/// A reader position is scoped to a live account epoch. Never persist message IDs.
final class SpyderReadingPositions {
    private var values: [String: String] = [:]
    private var epoch: Int?
    func position(peer: String, epoch: Int?) -> String? {
        guard let epoch, epoch == self.epoch else { return nil }
        return values[peer]
    }
    func save(_ id: String?, peer: String, epoch: Int?) {
        guard let epoch else { return }
        if self.epoch != epoch { values.removeAll(); self.epoch = epoch }
        values[peer] = id
    }
    func reset() { values.removeAll(); epoch = nil }
}

struct ChatDetailView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.spyderChatSectionActive) private var sectionActive
    let contact: WalletContact
    let onBack: () -> Void
    var initialMessageID: String? = nil
    var runtimeEpoch: Int? = nil
    var onOpenContact: () -> Void = {}
    var isVisible = true
    var readingPositions: SpyderReadingPositions? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @GestureState private var dragging = false
    @State private var topID: String?
    @State private var pageVisible = false
    @State private var draft = ""
    @State private var sending = false
    @State private var sendNeedsRetry = false
    @State private var candidateDraft = SpyderMessengerDraftRetry()
    @State private var choosingPersona = false
    @State private var changingPersona = false
    @State private var showingSecurity = false
    @State private var showingSearch = false
    @State private var showingMediaComposer = false
    @State private var mediaMessage: SpyderServerMessage?
    @State private var searchTarget: String?
    @State private var didInitialScroll = false
    @State private var visibleReadTask: Task<Void, Never>?
    @State private var readCandidates = Set<String>()
    @State private var loadedOnce = false
    @State private var retryingHistory = false
    @State private var localReactions: [String: String] = [:]
    @State private var lastTypingAt = Date.distantPast
    @FocusState private var composerFocused: Bool

    private var currentRuntime: Bool {
        !chat.usesCandidateEvents || (runtimeEpoch != nil && runtimeEpoch == chat.candidateMessageEpoch)
    }
    private var allMessages: [SpyderServerMessage] { currentRuntime ? chat.messageByPeer[contact.id] ?? [] : [] }
    private var messages: [SpyderServerMessage] { chat.usesCandidateEvents ? allMessages : allMessages.filter { !$0.verified || !($0.text.hasPrefix(SpyderChatReaction.prefix)) } }
    private var syncedReactions: [String: [String: String]] { SpyderChatReaction.state(allMessages) }
    @State private var sendingReaction = false
    @State private var replyTarget: String?
    @State private var editTarget: SpyderServerMessage?
    @State private var editText = ""
    @State private var editClient = SpyderMessengerDraftRetry()
    @State private var forwardTarget: SpyderServerMessage?
    @State private var forwardPeer: String?
    @State private var forwardTask: Task<Void, Never>?
    @State private var forwardCommitting = false
    @State private var forwardError: String?
    @State private var forwardClient = SpyderMessengerDraftRetry()
    @State private var hidingTarget: SpyderServerMessage?
    @State private var draftRestored = false
    @State private var loadingOlder = false
    @State private var nativeWorking = false
    @State private var showingProfile = false
    private var nativeState: SpyderNativeWalletBackend.LocalState? { currentRuntime ? chat.nativeChatState[contact.id] : nil }
    private var replyPreview: SpyderServerMessage? { replyTarget.flatMap(lookup) }
    private var draftKey: Data {
        Data("\(chat.candidateMessageEpoch ?? -1):\(replyTarget ?? ""):\(draft):\(sending):\(draftRestored)".utf8)
    }
    private var restoredAttempt: String? {
        nativeState?.retryID(text: cleanDraft, reply: replyTarget)
    }
    private var retryingText: Bool {
        chat.usesCandidateEvents && !sending && pendingSend == nil && !cleanDraft.isEmpty &&
            (sendNeedsRetry || restoredAttempt != nil)
    }
    private var needsDraftWrite: Bool {
        // Never resurrect a draft after an interrupted commit. The journal
        // owns the staged version and the user can retry the exact attempt.
        guard let state = nativeState, restoredAttempt == nil else { return false }
        return !state.draft.utf8.elementsEqual(draft.utf8) || state.draft_reply != replyTarget
    }
    private var peerAvatar: SpyderPersonaAvatar? { chat.contacts.first(where: { $0.id == contact.id })?.avatar }
    private var summary: SpyderConversationSummary? { chat.conversations.first(where: { $0.id == contact.id }) }
    private var cleanDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftFits: Bool { SpyderConversationPolicy.permitsDraft(cleanDraft) && SpyderConversationPolicy.canStoreDraft(draft) }
    private var canSend: Bool { currentRuntime && pendingSend == nil && (!chat.usesCandidateEvents || connection != .failed) && (!chat.usesCandidateEvents || (chat.candidateReady && draftRestored && nativeState?.privacy?.blocked == false)) && chat.encryptionReady && !sending && !changingPersona && !cleanDraft.isEmpty && draftFits }
    private var reactionScope: String? { SpyderMessengerFolderStore.key(persona: chat.activePersonaID, server: chat.serverAddress) }
    // Keep continuous geometry changes out of the SwiftUI dependency graph.
    // Publish only membership changes and transitions into/out of the tail.
    private final class Layout {
        var viewport = CGRect.zero
        var bottom = CGRect.zero
        var incoming: [String: CGRect] = [:]
        var nearEnd: Bool {
            !bottom.isEmpty && !viewport.isEmpty &&
                bottom.minY <= viewport.maxY + 16 && bottom.maxY >= viewport.minY - 16
        }
    }
    private struct Jump: Equatable {
        let target: String
        var origin: String? = nil
    }
    @State private var layout = Layout()
    @State private var atBottom = false
    @State private var timelineIndex = SpyderTimelineIndex()
    @State private var firstUnread: String?
    @State private var visibleIncoming = Set<String>()
    @State private var jump: Jump?
    @State private var returnID: String?
    @State private var missingTarget = false
    @State private var highlight: String?
    @AccessibilityFocusState private var readingFocus: String?

    private var readable: Bool { currentRuntime && sectionActive && pageVisible && scenePhase == .active && isVisible && !choosingPersona && !showingSecurity && !showingSearch && !showingMediaComposer && mediaMessage == nil && editTarget == nil && forwardTarget == nil && hidingTarget == nil && !showingProfile }

    private var followsTail: Bool {
        SpyderConversationPolicy.followTail(readable: readable && jump == nil && !voiceOver, nearEnd: atBottom,
                                            dragging: dragging, loadingEarlier: loadingOlder)
    }

    private func lookup(_ id: String) -> SpyderServerMessage? {
        guard let message = timelineIndex.row(id, in: messages), message.verified else { return nil }
        return message
    }

    private func refreshIndex(_ history: [SpyderServerMessage]) {
        let owner = chat.activePersonaID
        let index = SpyderTimelineIndex(history, verified: { $0.verified }, unread: {
            $0.sender_id == contact.id && $0.recipient_id == owner && $0.read_at == nil
        })
        if index != timelineIndex { timelineIndex = index }
        if let returnID, !index.contains(returnID) { self.returnID = nil }
    }

    private func positionOnOpen(_ proxy: ScrollViewProxy) {
        guard currentRuntime, !didInitialScroll, !messages.isEmpty else { return }
        let saved = readingPositions?.position(peer: contact.id, epoch: runtimeEpoch)
        if !loadedOnce, chat.usesCandidateEvents, nativeState?.privacy == nil { return }
        if !loadedOnce, let target = initialMessageID ?? saved, !timelineIndex.contains(target) { return }
        let showUnread = chat.usesCandidateEvents && nativeState?.privacy?.blocked == false
        firstUnread = showUnread ? timelineIndex.firstUnread : nil
        switch timelineIndex.landing(requested: initialMessageID, saved: saved, showUnread: showUnread) {
        case .result(let id):
            proxy.scrollTo(id, anchor: .center)
            highlight = id
        case .resume(let id), .unread(let id):
            proxy.scrollTo(id, anchor: .top)
        case .latest:
            proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom)
        }
        didInitialScroll = true
        if let requested = initialMessageID, !timelineIndex.contains(requested), loadedOnce {
            jump = Jump(target: requested)
        }
    }

    /// Search the bounded local journal only after an explicit tap. Stop on
    /// suspension, cancellation, lack of progress or the provider's page limit.
    private func findReference(_ request: Jump, proxy: ScrollViewProxy) async {
        guard !Task.isCancelled, jump == request else { return }
        guard readable else { jump = nil; return }
        visibleReadTask?.cancel()
        readCandidates.removeAll()
        defer {
            if !Task.isCancelled, jump == request {
                jump = nil
                acknowledgeVisible()
            }
        }
        missingTarget = false
        var loaded = 0
        while !messages.contains(where: { $0.verified && $0.id == request.target }) {
            guard chat.usesCandidateEvents, !loadingOlder, loaded < 7, chat.nativeMoreHistory.contains(contact.id) else {
                missingTarget = true
                return
            }
            let first = messages.first?.id
            await chat.loadOlderNative(peer: contact.id)
            guard !Task.isCancelled, readable, jump == request else { return }
            if first == messages.first?.id { missingTarget = true; return }
            loaded += 1
        }
        // Give the newly committed page a layout pass before requesting its ID.
        if loaded != 0 { await Task.yield() }
        guard !Task.isCancelled, readable, jump == request, !dragging,
              messages.contains(where: { $0.id == request.target && $0.verified }) else { return }
        returnID = request.origin
        highlight = request.target
        withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion || voiceOver)) {
            proxy.scrollTo(request.target, anchor: .center)
        }
    }

    @ViewBuilder private var referenceBar: some View {
        if jump != nil || missingTarget {
            HStack(spacing: 12) {
                if jump != nil {
                    ProgressView().controlSize(.small)
                    Text(sidText("Ищем в истории…", "Finding the message…", "Xabar qidirilmoqda…"))
                } else {
                    Text(sidText("Сообщение недоступно в истории на устройстве.",
                                 "This message isn’t available in local history.",
                                 "Qurilmadagi tarixda bu xabar mavjud emas."))
                }
                Spacer(minLength: 0)
                Button(jump == nil ? sidText("Закрыть", "Close", "Yopish") : sidText("Отмена", "Cancel", "Bekor qilish")) {
                    jump = nil
                    missingTarget = false
                }.frame(minWidth: 44, minHeight: 44)
            }.font(.subheadline).padding(.horizontal, WalletTheme.Conversation.inset)
                .foregroundStyle(WalletTheme.ink).background(WalletTheme.surface)
        } else if chat.usesCandidateEvents, let pin = nativeState?.pinned_message {
            Button { jump = Jump(target: pin) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "pin.fill").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sidText("Закреплено у вас", "Pinned for you", "Sizda mahkamlangan")).font(.caption.bold())
                        Text(verbatim: lookup(pin)?.text ?? sidText("Найти в истории", "Find in history", "Tarixdan topish"))
                            .font(.subheadline).lineLimit(1)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: WalletTheme.Conversation.hitTarget)
                    .contentShape(Rectangle()).background(WalletTheme.surface)
            }.buttonStyle(.plain).foregroundStyle(WalletTheme.ink)
                .disabled(loadingOlder).accessibilityIdentifier("chat.pinned")
                .contextMenu {
                    Button {
                        if readable, let epoch = runtimeEpoch {
                            Task { _ = await chat.changeNativeState(peer: contact.id, change: .pinMessage(nil), requiredEpoch: epoch) }
                        }
                    } label: { Label(sidText("Открепить у себя", "Unpin for me", "Mahkamlashni bekor qilish"), systemImage: "pin.slash") }
                }
        }
    }

    @ViewBuilder private func readingControls(_ proxy: ScrollViewProxy) -> some View {
        if didInitialScroll && !messages.isEmpty && jump == nil {
            HStack(spacing: 12) {
                if let returnID {
                    Button { jump = Jump(target: returnID) } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .frame(width: 44, height: 44)
                    }.buttonStyle(.plain).spyderControlGlass()
                        .accessibilityLabel(sidText("Вернуться к ответу", "Return to reply", "Javobga qaytish"))
                        .accessibilityIdentifier("chat.return")
                }
                if !atBottom {
                    let count = timelineIndex.unreadBelow(top: topID, visibleIncoming: visibleIncoming)
                    Button {
                        returnID = nil
                        withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion || voiceOver)) {
                            proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom)
                        }
                        if voiceOver { readingFocus = messages.last?.id }
                    } label: {
                        Image(systemName: "chevron.down").font(.body.weight(.semibold))
                            .frame(width: 44, height: 44)
                    }.buttonStyle(.plain).spyderControlGlass()
                        .overlay(alignment: .top) {
                            if count > 0 {
                                Text(count > 99 ? "99+" : String(count))
                                    .font(.caption.weight(.bold)).monospacedDigit()
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(WalletTheme.accent, in: Capsule()).foregroundStyle(WalletTheme.contrast)
                                    .fixedSize().offset(y: -10).accessibilityHidden(true).allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(sidText("К последним сообщениям", "Latest messages", "So‘nggi xabarlarga o‘tish"))
                        .accessibilityValue(count == 0 ? "" : sidText("Непрочитанных ниже — \(count)", "\(count) unread below", "Quyida \(count) ta o‘qilmagan xabar"))
                        .accessibilityIdentifier("chat.latest")
                }
            }.padding(12)
        }
    }

    private var conversationStatus: String {
        if nativeState?.privacy?.blocked == true { return sidText("Заблокировано", "Blocked", "Bloklangan") }
        if summary?.typing == true { return sidText("печатает…", "typing…", "yozmoqda…") }
        if summary?.online == true { return sidText("В сети", "Online", "Onlayn") }
        return chat.encryptionReady
            ? sidText("Личный чат", "Direct chat", "Shaxsiy chat")
            : sidText("Подготовка ключей", "Preparing keys", "Kalitlar tayyorlanmoqda")
    }

    private func timelineRows(_ history: [SpyderServerMessage]) -> some View {
        LazyVStack(spacing: 0) {
            if chat.usesCandidateEvents && chat.nativeMoreHistory.contains(contact.id) {
                Button {
                    guard readable, !loadingOlder, jump == nil else { return }
                    loadingOlder = true
                    Task {
                        defer { loadingOlder = false }
                        await chat.loadOlderNative(peer: contact.id)
                        // scrollPosition keeps the current item, even if the
                        // user moved during this fetch. Never jump to page[0].
                    }
                } label: {
                    Group {
                        if loadingOlder { ProgressView() }
                        else { Text(sidText("Загрузить ранние сообщения", "Load older messages", "Avvalgi xabarlarni yuklash")) }
                    }.frame(minHeight: 44)
                }.disabled(loadingOlder || jump != nil).accessibilityIdentifier("chat.older")
            }
            if !loadedOnce && history.isEmpty {
                ProgressView(sidText("Загружаем переписку…", "Loading conversation…", "Xabarlar yuklanmoqda…")).padding(32)
            } else if history.isEmpty && chat.usesCandidateEvents && chat.messageByPeer[contact.id] == nil {
                VStack(spacing: 12) {
                    Text(sidText("Не удалось загрузить переписку.", "Couldn’t load the conversation.", "Suhbatni yuklab bo‘lmadi."))
                        .multilineTextAlignment(.center).foregroundStyle(WalletTheme.secondary)
                    if retryingHistory {
                        ProgressView()
                    } else {
                        Button(sidText("Повторить", "Retry", "Qayta urinish")) {
                            guard readable, !retryingHistory else { return }
                            retryingHistory = true
                            Task {
                                defer { retryingHistory = false }
                                guard readable, !Task.isCancelled else { return }
                                await chat.loadMessages(peer: contact.id)
                            }
                        }.buttonStyle(SpyderActionButtonStyle(.secondary))
                            .accessibilityIdentifier("chat.retryHistory")
                    }
                }.frame(maxWidth: 360).padding(WalletTheme.pageInset)
            } else if history.isEmpty && !chat.connected {
                ContentUnavailableView(sidText("Нет соединения", "No connection", "Aloqa yo‘q"), systemImage: "wifi.slash", description: Text(sidText("История появится после подключения к Spyder.", "History will appear once Spyder reconnects.", "Spyder qayta ulangach, xabarlar ko‘rinadi.")))
            } else if history.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.title2.weight(.medium)).frame(width: 56, height: 56)
                        .background(WalletTheme.surface, in: Circle())
                        .accessibilityHidden(true)
                    Text(verbatim: contact.name).font(.headline)
                    if nativeState?.privacy?.blocked != true {
                        Text(sidText("Напиши первое сообщение", "Send the first message", "Birinchi xabarni yozing"))
                            .font(.subheadline).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
                    }
                }.padding(.vertical, 32).padding(.horizontal, WalletTheme.pageInset)
            }
            ForEach(SpyderIndexedRows(history)) { row in
                timelineRow(row.index, message: row.value, history: history)
                    .id(row.id)
            }
            Color.clear.frame(height: 1)
                .id(SpyderTimelineAnchor.bottom)
                .background(GeometryReader { geometry in
                    Color.clear.preference(key: SpyderChatBottomKey.self, value: geometry.frame(in: .global))
                }).accessibilityHidden(true)
        }
        .scrollTargetLayout()
        .frame(maxWidth: .infinity)
        .padding(.horizontal, WalletTheme.Conversation.inset).padding(.vertical, 12)
    }

    private func timeline(_ history: [SpyderServerMessage], proxy: ScrollViewProxy) -> some View {
        ScrollView {
            timelineRows(history)
        }
        .scrollPosition(id: $topID, anchor: .top)
        .accessibilityIdentifier("chat.history")
        .simultaneousGesture(DragGesture(minimumDistance: 3).updating($dragging) { _, value, _ in value = true })
        .background(GeometryReader { geometry in
            Color.clear.preference(key: SpyderChatViewportKey.self, value: geometry.frame(in: .global))
        })
        .onPreferenceChange(SpyderChatViewportKey.self) { next in
            let keepEnd = followsTail && !layout.viewport.isEmpty && !next.isEmpty && next.height < layout.viewport.height
            layout.viewport = next
            if atBottom != layout.nearEnd { atBottom = layout.nearEnd }
            if keepEnd { proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom) }
            acknowledgeVisible()
        }
        .onPreferenceChange(SpyderChatMessageFramesKey.self) { frames in
            layout.incoming = frames
            acknowledgeVisible()
        }
        .scrollDismissesKeyboard(.interactively)
        .onPreferenceChange(SpyderChatBottomKey.self) { next in
            layout.bottom = next
            if atBottom != layout.nearEnd { atBottom = layout.nearEnd }
        }
        .onChange(of: loadedOnce) { _, loaded in
            if loaded {
                refreshIndex(messages)
                positionOnOpen(proxy)
            }
        }
        .onChange(of: history, initial: true) { old, current in
            refreshIndex(current)
            if current.isEmpty {
                firstUnread = nil
                didInitialScroll = false
                return
            }
            if !didInitialScroll { positionOnOpen(proxy); return }
            guard followsTail, let tail = old.last?.id, current.last?.id != tail,
                  timelineIndex.contains(tail) else { return }
            withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion)) {
                proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom)
            }
        }
        .task(id: jump) {
            guard let jump else { return }
            await findReference(jump, proxy: proxy)
        }
        .task(id: highlight) {
            guard let highlight else { return }
            if voiceOver {
                await Task.yield()
                guard readable, !Task.isCancelled else { return }
                readingFocus = highlight
            }
            do { try await Task.sleep(for: .milliseconds(1400)) } catch { return }
            guard !Task.isCancelled, self.highlight == highlight else { return }
            withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion)) {
                self.highlight = nil
            }
        }
        .onChange(of: dragging) { _, active in
            if active, jump != nil { jump = nil }
        }
        .overlay(alignment: .bottomTrailing) { readingControls(proxy) }
    }

    private var conversationContent: some View {
        let history = messages
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    referenceBar
                    timeline(history, proxy: proxy)
                }
                .sheet(isPresented: $showingSearch, onDismiss: {
                    if readable, let target = searchTarget { jump = Jump(target: target) }
                    searchTarget = nil
                }) {
                    SpyderMessengerHistoryView(peerID: contact.id, onSelect: { searchTarget = $0 })
                }
            }
            // Measure only unobscured rows. The system keyboard resizes this
            // stack, with no keyboard notifications or manual height offsets.
            composer.layoutPriority(1)
        }
        .background(WalletTheme.canvas.ignoresSafeArea())
        .spyderConcealWhenInactive()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { if chat.usesCandidateEvents { showingProfile = true } else { onOpenContact() } } label: {
                    HStack(spacing: 8) {
                        if !typeSize.isAccessibilitySize {
                            SpyderProfileAvatarView(motion: peerAvatar?.motion ?? .quiet,
                                accent: peerAvatar?.color ?? .blue, diameter: 32,
                                seed: peerAvatar?.seed ?? "").accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: contact.name).font(.subheadline.bold()).lineLimit(1).truncationMode(.middle)
                            if !typeSize.isAccessibilitySize {
                                Text(conversationStatus).font(.caption).foregroundStyle(WalletTheme.secondary).lineLimit(1)
                            }
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle()).foregroundStyle(WalletTheme.ink)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: contact.name))
                        .accessibilityValue(conversationStatus)
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("chat.contactProfile")
                    .accessibilityHint(sidText("Открыть профиль, пожаловаться или заблокировать", "Open profile, report or block", "Profilni ochish, shikoyat qilish yoki bloklash"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { openSearch() } label: {
                    Image(systemName: "magnifyingglass").frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel(sidText("Поиск в переписке", "Search conversation", "Suhbatdan qidirish"))
            }
        }
    }

    private var presentedContent: some View {
        conversationContent
        .sheet(isPresented: $showingProfile) {
            NavigationStack {
                List {
                    Section {
                        Text(verbatim: contact.name).font(.title2.bold()).textSelection(.enabled)
                        if !contact.handle.isEmpty && contact.name != contact.handle {
                            Text(verbatim: contact.handle).textSelection(.enabled)
                        }
                    }
                    if chat.usesCandidateEvents, currentRuntime, let runtimeEpoch {
                        SpiderContactPrivacyControls(peer: contact.id, expectedEpoch: runtimeEpoch)
                    }
                    Section(sidText("Идентификатор собеседника", "Contact ID", "Suhbatdosh ID raqami")) {
                        Text(verbatim: contact.id).font(.footnote.monospaced()).textSelection(.enabled)
                    }
                }
                .navigationTitle(sidText("Профиль собеседника", "Contact profile", "Suhbatdosh profili"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(sidText("Готово", "Done", "Tayyor")) { showingProfile = false }
                    }
                }
            }.privacySensitive().spyderConcealWhenInactive()
        }
        .sheet(item: $editTarget) { message in
            NavigationStack {
                Form { TextField(sidText("Сообщение…", "Message…", "Xabar…"), text: $editText, axis: .vertical).lineLimit(3...8) }
                    .navigationTitle(sidText("Редактировать", "Edit", "Tahrirlash"))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Отмена", "Cancel", "Bekor qilish")) { editTarget = nil } }; ToolbarItem(placement: .confirmationAction) {
                        Button(sidText("Сохранить", "Save", "Saqlash")) { commitEdit(message) }.disabled(nativeWorking || editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editText.count > 2000 || editText.utf8.count > 10000)
                    } }
            }.interactiveDismissDisabled(nativeWorking)
        }
        .sheet(item: $forwardTarget, onDismiss: {
            forwardTask?.cancel()
            forwardError = nil
        }) { message in forwardSheet(message) }
        .confirmationDialog(sidText("Удалить сообщение у себя?", "Delete message for you?", "Xabar faqat sizda o‘chirilsinmi?"), isPresented: Binding(get: { hidingTarget != nil }, set: { if !$0 { hidingTarget = nil } }), titleVisibility: .visible, presenting: hidingTarget) { message in
            Button(sidText("Удалить у себя", "Delete for me", "Faqat menda o‘chirish"), role: .destructive) { hidingTarget = nil; performNative(message, .hide) }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) { hidingTarget = nil }
        } message: { _ in Text(sidText("Сообщение исчезнет из вашей истории. Копия собеседника не удаляется.", "Your copy will disappear from your history. The other person keeps theirs.", "Xabar sizning tarixingizdan o‘chadi. Suhbatdoshingizdagi nusxa saqlanadi.")) }
        .sheet(isPresented: $showingMediaComposer) { SpyderChatMediaComposer(peer: contact.id, runtimeEpoch: runtimeEpoch) }
        .sheet(item: $mediaMessage) { message in
            if message.verified {
                if chat.usesCandidateEvents, message.nativeAttachment?.valid == true {
                    SpyderChatMediaPreview(item: nil, message: message, peer: contact.id, runtimeEpoch: runtimeEpoch)
                } else if !chat.usesCandidateEvents, let item = SpyderChatAttachment.decode(message.text) {
                    SpyderChatMediaPreview(item: item, message: message, peer: contact.id, runtimeEpoch: runtimeEpoch)
                }
            }
        }
        .sheet(isPresented: $choosingPersona) { personaPicker }
        .sheet(isPresented: $showingSecurity) { securitySheet }
    }

    var body: some View {
        presentedContent
        .task(id: "\(chat.activePersonaID ?? "")-\(scenePhase == .active)-\(isVisible)-\(pageVisible)-\(sectionActive)") {
            guard currentRuntime, sectionActive, pageVisible, scenePhase == .active, isVisible else { return }
            chat.resumeDecryption()
            if chat.usesCandidateEvents && !draftRestored {
                await chat.refreshNativeState(peer: contact.id)
                guard !Task.isCancelled, currentRuntime else { return }
                if !draftRestored, let state = nativeState { draft = state.draft; replyTarget = state.draft_reply; draftRestored = true }
            }
            guard !Task.isCancelled, currentRuntime else { return }
            await chat.loadMessages(peer: contact.id)
            guard !Task.isCancelled, currentRuntime else { return }
            loadedOnce = true
            if chat.usesCandidateEvents, !didOfferFocus, draftRestored, readable, !voiceOver,
               messages.isEmpty, chat.messageByPeer[contact.id] != nil, initialMessageID == nil,
               nativeState?.privacy?.blocked == false {
                didOfferFocus = true
                composerFocused = true
            }
            if !chat.usesCandidateEvents { await chat.loadConversationSummaries() }
            acknowledgeVisible()
            if chat.usesCandidateEvents {
                // New engine publishes local journal changes; no HTTP polling.
                for await _ in chat.candidateChanges() {
                    guard !Task.isCancelled, currentRuntime, sectionActive, pageVisible, scenePhase == .active, isVisible else { break }
                    await chat.loadMessages(peer: contact.id, onlyIfChanged: true)
                    acknowledgeVisible()
                }
                return
            }
            while !Task.isCancelled {
                await chat.updatePresence(active: true)
                do { try await Task.sleep(for: .seconds(3)) } catch { break }
                guard !Task.isCancelled, currentRuntime, sectionActive, pageVisible, scenePhase == .active, isVisible else { break }
                await chat.loadMessages(peer: contact.id)
                await chat.loadConversationSummaries()
                acknowledgeVisible()
                if readable && !draft.isEmpty { await chat.updateTyping(peer: contact.id, active: true) }
            }
        }
        .task(id: connectionScope) { await connectForComposing() }
        .task(id: draftKey) {
            guard chat.usesCandidateEvents, draftRestored, readable, !sending, let epoch = runtimeEpoch else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled, readable, !sending, SpyderConversationPolicy.canStoreDraft(draft) else { return }
            if needsDraftWrite {
                _ = await chat.changeNativeState(peer: contact.id, change: .draft(draft, replyTarget), requiredEpoch: epoch)
            }
        }
        .task(id: "typing-\(connection == .ready)-\(chat.candidateMessageEpoch ?? -1)-\(readable)-\(!draft.isEmpty)") {
            guard chat.usesCandidateEvents, connection == .ready, readable, !draft.isEmpty, let epoch = runtimeEpoch else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard readable, !draft.isEmpty, !Task.isCancelled, chat.candidateMessageEpoch == epoch else { return }
                await chat.updateTyping(peer: contact.id, active: true, requiredEpoch: epoch)
            }
        }
        .onChange(of: nativeState) { _, state in
            if chat.usesCandidateEvents, !draftRestored, let state, !sending {
                if draft.isEmpty { draft = state.draft; replyTarget = state.draft_reply }
                draftRestored = true
            }
        }
        .onChange(of: nativeState?.privacy?.blocked) { _, blocked in
            if blocked == false { acknowledgeVisible() }
            else {
                visibleReadTask?.cancel()
                readCandidates.removeAll()
                pendingSend = nil
            }
        }
        .onChange(of: replyTarget) { _, _ in pendingSend = nil; sendNeedsRetry = false; candidateDraft = SpyderMessengerDraftRetry() }
        .sensoryFeedback(.selection, trigger: replyTarget) { _, next in next != nil && composerFocused && readable }
        .onChange(of: Data(draft.utf8)) { _, _ in
            let value = draft
            pendingSend = nil
            sendNeedsRetry = false
            if chat.usesCandidateEvents { candidateDraft.changed(to: value.trimmingCharacters(in: .whitespacesAndNewlines) + "\u{0}" + (replyTarget ?? "")) }
            guard readable, !chat.usesCandidateEvents || connection == .ready else { return }
            if value.isEmpty || Date().timeIntervalSince(lastTypingAt) > 2 {
                lastTypingAt = Date()
                let epoch = runtimeEpoch
                Task { await chat.updateTyping(peer: contact.id, active: !value.isEmpty, requiredEpoch: epoch) }
            }
        }
        .onChange(of: readable) { _, value in
            if !value { jump = nil; highlight = nil; pendingSend = nil; visibleReadTask?.cancel(); readCandidates.removeAll(); if pageVisible { flushDraft() } }
            else { acknowledgeVisible() }
        }
        .onChange(of: showingSearch) { _, active in if active { stopTyping() } }
        .onAppear { pageVisible = true; reloadLocalReactions() }
        .onChange(of: reactionScope) { _, _ in reloadLocalReactions() }
        .onDisappear {
            visibleReadTask?.cancel()
            readCandidates.removeAll()
            if currentRuntime, didInitialScroll, !layout.viewport.isEmpty {
                readingPositions?.save(atBottom ? nil : topID, peer: contact.id, epoch: runtimeEpoch)
            }
            pendingSend = nil
            flushDraft()
            pageVisible = false; stopTyping()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                pendingSend = nil; flushDraft(); stopTyping(); showingSearch = false; searchTarget = nil
                localReactions = [:]; mediaMessage = nil; editTarget = nil; editText = ""; forwardTarget = nil; hidingTarget = nil
                // Keep a concealed report mounted during system authentication.
                if phase == .background { showingProfile = false }
            } else { reloadLocalReactions() }
        }
        .onChange(of: sectionActive) { _, active in if !active { stopTyping(); mediaMessage = nil; showingMediaComposer = false; showingProfile = false } }
        .onChange(of: isVisible) { _, active in if !active { stopTyping(); showingProfile = false } }
        .alert("Spyder", isPresented: Binding(get: { chat.errorMessage != nil }, set: { if !$0 { chat.errorMessage = nil } })) {
            Button(sidText("Закрыть", "Close", "Yopish"), role: .cancel) { chat.errorMessage = nil }
        } message: { Text(chat.errorMessage ?? "") }
    }

    private func flushDraft() {
        guard chat.usesCandidateEvents, currentRuntime, draftRestored, !sending, let epoch = runtimeEpoch,
              SpyderConversationPolicy.canStoreDraft(draft),
              needsDraftWrite else { return }
        let text = draft, reply = replyTarget
        Task { @MainActor in
            guard currentRuntime, !sending, draft.utf8.elementsEqual(text.utf8), replyTarget == reply, needsDraftWrite else { return }
            _ = await chat.changeNativeState(peer: contact.id, change: .draft(text, reply), requiredEpoch: epoch)
        }
    }

    private enum Connection { case preparing, ready, failed }
    @State private var connection: Connection = .preparing
    @State private var showConnectionHint = false
    @State private var connectionAttempt = UUID()
    @State private var pendingSend: SpyderFirstSendIntent?
    @State private var didOfferFocus = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var connectionScope: String? {
        guard currentRuntime, let runtimeEpoch, sectionActive, isVisible, pageVisible, scenePhase == .active,
              draftRestored, nativeState?.privacy?.blocked == false else { return nil }
        return "\(runtimeEpoch)-\(contact.id)-\(connectionAttempt)"
    }

    private func connectForComposing() async {
        guard let scope = connectionScope, let epoch = runtimeEpoch else {
            pendingSend = nil
            connection = .preparing
            return
        }
        connection = .preparing
        showConnectionHint = false
        let hint = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if !Task.isCancelled, connectionScope == scope, connection == .preparing { showConnectionHint = true }
        }
        defer { hint.cancel() }
        do {
            try await chat.establishCandidateSession(peer: contact.id, requiredEpoch: epoch)
            guard !Task.isCancelled, connectionScope == scope, currentRuntime else { return }
            connection = .ready
            if let intent = pendingSend {
                pendingSend = nil
                if intent.matches(owner: chat.activePersonaID, peer: contact.id, epoch: runtimeEpoch,
                                  text: draft, reply: replyTarget, visible: readable) { send() }
            }
        } catch {
            guard !Task.isCancelled, connectionScope == scope, currentRuntime else { return }
            pendingSend = nil
            connection = .failed
            flushDraft()
        }
    }

    @ViewBuilder private var connectionNotice: some View {
        if chat.usesCandidateEvents, nativeState?.privacy?.blocked == false {
            if connection == .failed {
                HStack(spacing: 12) {
                    Text(sidText("Нет связи с собеседником. Можно продолжать писать.",
                                 "Can’t reach this person. You can keep writing.",
                                 "Suhbatdosh bilan aloqa yo‘q. Yozishda davom eting."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button(sidText("Повторить", "Retry", "Qayta urinish")) {
                        connection = .preparing
                        connectionAttempt = UUID()
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 44).accessibilityIdentifier("chat.retryConnection")
                }.padding(.horizontal, WalletTheme.Conversation.inset)
            } else if connection == .preparing && (showConnectionHint || pendingSend != nil) {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(pendingSend == nil
                         ? sidText("Подключаемся… Можно писать", "Connecting… You can type", "Ulanmoqda… Yozishingiz mumkin")
                         : sidText("Отправим после подключения", "Will send when connected", "Ulangach yuboriladi"))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if pendingSend != nil {
                        Button(sidText("Отменить", "Cancel", "Bekor qilish")) { pendingSend = nil }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44).accessibilityIdentifier("chat.cancelFirstSend")
                    }
                }.frame(minHeight: 36).padding(.horizontal, WalletTheme.Conversation.inset)
                    .accessibilityIdentifier("chat.connecting")
            } else if connection == .ready && retryingText && draftFits {
                Label(sidText("Отправка не подтверждена. При повторе проверим очередь.",
                              "Send unconfirmed. Retry to check the queue first.",
                              "Yuborish tasdiqlanmadi. Qayta urinishda navbatni tekshiramiz."),
                      systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, WalletTheme.Conversation.inset).padding(.vertical, 6)
                    .accessibilityIdentifier("chat.retryNotice")
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            connectionNotice
            if chat.usesCandidateEvents && (!draftRestored || nativeState == nil) && loadedOnce {
                Button(sidText("Загрузить черновик", "Retry loading draft", "Qoralamani qayta yuklash")) { Task { await chat.refreshNativeState(peer: contact.id) } }.font(.footnote).frame(minHeight: 44)
            }
            if chat.usesCandidateEvents, replyTarget != nil, nativeState?.privacy?.blocked == false {
                HStack(spacing: 8) {
                    Button {
                        if let target = replyTarget, readable { jump = Jump(target: target) }
                    } label: {
                        HStack {
                            Image(systemName: "arrowshape.turn.up.left").accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sidText("Ответ", "Reply", "Javob")).font(.caption.bold())
                                Text(verbatim: replyPreview?.text ?? sidText("Найти исходное сообщение", "Find original message", "Asl xabarni topish"))
                                    .font(.subheadline).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(loadingOlder || jump != nil)
                        .accessibilityHint(sidText("Перейти к исходному сообщению", "Go to original message", "Asl xabarga o‘tish"))
                    Button { replyTarget = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel(sidText("Отменить ответ", "Cancel reply", "Javobni bekor qilish")).disabled(sending)
                }.padding(.horizontal, WalletTheme.Conversation.inset).background(WalletTheme.surface)
            }
            if !SpyderConversationPolicy.canStoreDraft(draft) {
                Text(sidText("Черновик слишком большой и не сохранится. Сократи текст.", "Draft too long to save. Shorten it.", "Qoralama saqlash uchun juda uzun. Matnni qisqartiring."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary).padding(.horizontal, 12)
            } else if !draftFits {
                Text(sidText("Сократи текст до 2000 символов и 10 КБ.", "Shorten the text to 2,000 characters and 10 KB.", "Matnni 2000 ta belgi va 10 KB gacha qisqartiring."))
                    .font(.caption).foregroundStyle(WalletTheme.secondary).padding(.horizontal, 12)
            } else if !chat.encryptionReady {
                Text(sidText("Ожидаем готовность ключей шифрования", "Waiting for encryption keys", "Shifrlash kalitlari kutilmoqda")).font(.caption).foregroundStyle(WalletTheme.secondary)
            }
            if chat.usesCandidateEvents && nativeState?.privacy?.blocked == true {
                Button { showingProfile = true } label: {
                    Label(sidText("Открыть профиль для разблокировки", "Open profile to unblock", "Blokdan chiqarish uchun profilni oching"), systemImage: "lock.fill")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44).padding(.horizontal)
                }.accessibilityIdentifier("chat.blocked.profile")
            } else {
                SpyderNativeComposer(spacing: 8, horizontalInset: WalletTheme.Conversation.inset) { composerContent }
            }
        }
    }

    private var composerContent: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if chat.usesCandidateEvents {
                Button { composerFocused = false; showingMediaComposer = true } label: {
                    Image(systemName: "plus").font(.body.weight(.medium)).frame(width: 44, height: 44)
                }.spyderControlGlass().disabled(connection != .ready || !chat.candidateReady || !draftRestored || sending || nativeState?.privacy?.blocked != false).accessibilityLabel(sidText("Вложения", "Attachments", "Biriktirmalar")).accessibilityIdentifier("chat.attach")
            } else { Menu {
                Button { composerFocused = false; showingMediaComposer = true } label: { Label(sidText("Фото, видео, голосовое, файл", "Photo, video, voice message or file", "Rasm, video, ovozli xabar yoki fayl"), systemImage: "paperclip") }.disabled(!chat.encryptionReady)
                Button { openSearch() } label: { Label(sidText("Поиск в переписке", "Search conversation", "Suhbatdan qidirish"), systemImage: "magnifyingglass") }
                Button(action: onOpenContact) { Label(sidText("Профиль собеседника", "Contact profile", "Suhbatdosh profili"), systemImage: "person.crop.circle") }
                Button { choosingPersona = true } label: { Label(sidText("Личность · ", "Identity · ", "ID · ") + chat.myName, systemImage: "person.crop.circle.badge.checkmark") }
                Button { showingSecurity = true } label: { Label(sidText("Проверить ключи", "Verify keys", "Kalitlarni tekshirish"), systemImage: "lock.shield") }
            } label: {
                Image(systemName: "plus").font(.body.weight(.medium)).frame(width: 44, height: 44)
            }.spyderControlGlass().accessibilityLabel(sidText("Другие действия в чате", "More conversation actions", "Suhbatdagi boshqa amallar")) }
            TextField(sidText("Сообщение…", "Message…", "Xabar…"), text: $draft, axis: .vertical)
                .font(.body).lineLimit(1...(typeSize.isAccessibilitySize ? 2 : 5)).focused($composerFocused)
                .submitLabel(.return)
                .accessibilityLabel(sidText("Сообщение", "Message", "Xabar")).accessibilityIdentifier("chat.composer")
                .disabled(chat.usesCandidateEvents && (sending || !draftRestored || nativeState == nil))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Button(action: send) {
                Group {
                    if sending { ProgressView().tint(.white) }
                    else { Image(systemName: retryingText ? "arrow.clockwise" : "arrow.up").font(.headline) }
                }
                    .foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(canSend ? WalletTheme.accent : Color.gray, in: Circle())
            }.buttonStyle(.plain).disabled(!canSend)
                .accessibilityLabel(retryingText
                    ? sidText("Проверить и повторить отправку", "Check and retry sending", "Tekshirib, qayta yuborish")
                    : sidText("Отправить сообщение", "Send message", "Xabar yuborish"))
                .accessibilityIdentifier("chat.send")
        }
        .foregroundStyle(WalletTheme.ink)
    }

    private func dayHeader(_ day: Date) -> some View {
        let title = Calendar.current.isDateInToday(day) ? sidText("Сегодня", "Today", "Bugun") : Calendar.current.isDateInYesterday(day) ? sidText("Вчера", "Yesterday", "Kecha") : day.formatted(date: .abbreviated, time: .omitted)
        return Text(title).font(.caption.weight(.semibold))
            .foregroundStyle(WalletTheme.secondary).padding(.horizontal, 12).padding(.vertical, 6)
            .background(WalletTheme.surface, in: Capsule())
            .frame(maxWidth: .infinity).padding(.top, 10).padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func openSearch() {
        composerFocused = false; searchTarget = nil; showingSearch = true
    }

    private func reloadLocalReactions() {
        guard scenePhase == .active, let reactionScope else { localReactions = [:]; return }
        localReactions = SpyderLocalChatReactions.load(peer: contact.id, persona: reactionScope)
    }

    private func canMark(_ message: SpyderServerMessage) -> Bool {
        message.verified && !message.text.hasPrefix("spyder:")
    }

    private func mark(_ message: SpyderServerMessage, emoji: String) {
        guard readable, let reactionScope, canMark(message), matchesCurrentRow(message) else { return }
        localReactions = SpyderLocalChatReactions.toggle(peer: contact.id, messageID: message.id, emoji: emoji, persona: reactionScope)
    }

    private func publishReaction(_ message: SpyderServerMessage, _ emoji: String) {
        guard readable, !sendingReaction, message.verified, matchesCurrentRow(message), let owner = chat.activePersonaID else { return }
        let selected = syncedReactions[message.id]?[owner]
        guard let payload = SpyderChatReaction(target: message.id, emoji: selected == emoji ? nil : emoji).payload else { return }
        sendingReaction = true
        let epoch = runtimeEpoch
        Task { _ = await chat.sendMessage(to: contact.id, text: payload, requiredEpoch: epoch); sendingReaction = false }
    }

    private func timelineRow(_ index: Int, message: SpyderServerMessage, history: [SpyderServerMessage]) -> some View {
        let previous = index > 0 ? history[index - 1] : nil
        let date = SpyderMessengerTimeline.date(message.created_at)
        let before = previous.flatMap { SpyderMessengerTimeline.date($0.created_at) }
        let grouped = SpyderConversationPolicy.grouped(before, date, sameSender:
            firstUnread != message.id && previous?.sender_id == message.sender_id && previous?.verified == true && message.verified && message.replyTo == nil)
        return VStack(spacing: 0) {
            if let date, before.map({ !Calendar.current.isDate($0, inSameDayAs: date) }) ?? true {
                dayHeader(date)
            }
            if firstUnread == message.id {
                HStack {
                    Rectangle().frame(height: 1).foregroundStyle(WalletTheme.divider)
                    Text(sidText("Новые сообщения", "New messages", "Yangi xabarlar"))
                        .font(.caption.weight(.medium)).foregroundStyle(WalletTheme.secondary)
                        .layoutPriority(1).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    Rectangle().frame(height: 1).foregroundStyle(WalletTheme.divider)
                }.padding(.vertical, 8).accessibilityIdentifier("chat.unread")
            }
            messageRow(message, date: date, grouped: grouped)
                .padding(.top, grouped ? 3 : 10)
                .accessibilityElement(children: .contain)
                .accessibilityFocused($readingFocus, equals: message.id)
                .background(highlight == message.id ? WalletTheme.ink.opacity(0.08) : Color.clear,
                            in: RoundedRectangle(cornerRadius: WalletTheme.Conversation.bubble))
        }
    }

    private func messageRow(_ message: SpyderServerMessage, date: Date?, grouped: Bool) -> some View {
        let outgoing = chat.isOutgoing(message)
        let darkBubble = outgoing
        let radius = WalletTheme.Conversation.bubble, joint = WalletTheme.Conversation.joint
        let bubbleShape = UnevenRoundedRectangle(topLeadingRadius: !outgoing && grouped ? joint : radius,
            bottomLeadingRadius: outgoing ? radius : joint,
            bottomTrailingRadius: outgoing ? joint : radius, topTrailingRadius: outgoing && grouped ? joint : radius)
        return HStack(alignment: .bottom, spacing: 0) {
            if outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 44) }
            VStack(alignment: .leading, spacing: 7) {
                if chat.usesCandidateEvents {
                    if message.verified, let reply = message.replyTo {
                        Button {
                            if readable { jump = Jump(target: reply, origin: message.id) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sidText("Ответ", "Reply", "Javob")).font(.caption.bold())
                                Text(verbatim: lookup(reply)?.text ?? sidText("Найти исходное сообщение", "Find original message", "Asl xabarni topish"))
                                    .font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .frame(minHeight: 44, alignment: .leading)
                            .background((outgoing ? WalletTheme.Conversation.onOutgoing : WalletTheme.ink).opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(loadingOlder || jump != nil)
                            .accessibilityHint(sidText("Перейти к исходному сообщению", "Go to original message", "Asl xabarga o‘tish"))
                    }
                    if message.verified, let info = message.nativeAttachment, info.valid {
                        Button { guard readable else { return }; mediaMessage = message } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(info.filename, systemImage: info.kind == "photo" ? "photo" : info.kind == "video" ? "video" : info.kind == "voice" ? "waveform" : "doc").lineLimit(2)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(info.bytes), countStyle: .file)).font(.caption2)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(sidText("Открыть вложение ", "Open attachment ", "Biriktirmani ochish ") + info.filename)
                        if message.text != info.filename && !message.text.isEmpty { Text(verbatim: message.text).font(.body).textSelection(.enabled) }
                    } else {
                        Text(verbatim: message.verified ? message.text : sidText("Сообщение не подтверждено", "Unverified message", "Xabar tasdiqlanmagan")).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                } else if message.verified, let attachment = SpyderChatAttachment.decode(message.text) {
                    Button { guard readable else { return }; mediaMessage = message } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(attachment.kind.title, systemImage: attachment.kind.icon).font(.subheadline.weight(.semibold))
                            Text(attachment.name).lineLimit(2)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.count), countStyle: .file)).font(.caption2)
                        }
                    }.buttonStyle(.plain).accessibilityLabel(sidText("Открыть вложение ", "Open attachment ", "Biriktirmani ochish ") + attachment.name)
                } else {
                    Text(verbatim: message.verified ? message.text : sidText("Сообщение не подтверждено", "Unverified message", "Xabar tasdiqlanmagan")).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !chat.usesCandidateEvents, canMark(message), let emoji = localReactions[message.id] {
                    Text(emoji + sidText(" · Только у вас", " · Only you", " · Faqat sizda")).font(.caption2)
                        .foregroundStyle(darkBubble ? Color.white.opacity(0.85) : WalletTheme.secondary)
                        .accessibilityLabel(sidText("Видно только тебе · ", "Only you can see this · ", "Faqat sizga ko‘rinadi · ") + emoji)
                }
                if !chat.usesCandidateEvents, let reactions = syncedReactions[message.id], !reactions.isEmpty {
                    Text(reactions.values.sorted().joined(separator: " ")).font(.subheadline)
                        .accessibilityLabel(sidText("Реакции участников: ", "Reactions · ", "Reaksiyalar · ") + reactions.values.sorted().joined(separator: " "))
                }
                if chat.usesCandidateEvents {
                    let reactions = [message.localReaction, message.remoteReaction].compactMap { $0 }
                    if !reactions.isEmpty { Text(reactions.joined(separator: " ")).font(.subheadline).accessibilityLabel(sidText("Реакции участников: ", "Reactions · ", "Reaksiyalar · ") + reactions.joined(separator: " ")) }
                }
                let metadataLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 5))
                metadataLayout {
                    if (message.editRevision ?? 0) > 0 { Text(sidText("изменено", "edited", "tahrirlangan")).font(.caption2) }
                    if let date {
                        Text(date, style: .time).font(WalletTheme.Conversation.metadata)
                            .foregroundStyle(darkBubble ? WalletTheme.Conversation.secondaryOnOutgoing : WalletTheme.secondary)
                    }
                    if outgoing && message.verified {
                        let receipt = SpyderMessageReceipt(deliveredAt: message.delivered_at, readAt: message.read_at, queued: message.queued == true)
                        if chat.usesCandidateEvents, message.id == messages.last?.id {
                            Text(LocalizedStringKey(receipt.title)).font(WalletTheme.Conversation.metadata)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityHidden(true)
                        }
                        SpyderReceiptMark(state: receipt, accent: darkBubble ? .white : WalletTheme.ink)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(darkBubble ? WalletTheme.Conversation.onOutgoing : WalletTheme.ink)
            .background(darkBubble ? WalletTheme.Conversation.outgoing : WalletTheme.surface, in: bubbleShape)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(outgoing ? sidText("Вы", "You", "Siz") : contact.name)
            .modifier(SpyderTimelineReplyGesture(
                enabled: chat.usesCandidateEvents && readable && message.verified && draftRestored && !sending && nativeState?.privacy?.blocked == false,
                action: { beginReply(message) }, viewport: { layout.viewport }
            ))
            .accessibilityActions {
                if chat.usesCandidateEvents, message.verified, nativeState?.privacy?.blocked == false,
                   draftRestored, !sending {
                    Button(sidText("Ответить", "Reply", "Javob berish")) { beginReply(message) }
                }
            }
            .contextMenu {
                messageActions(message, outgoing: outgoing)
            }
            if !outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 44) }
        }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: SpyderChatMessageFramesKey.self,
                value: !outgoing && message.verified && (!chat.usesCandidateEvents || message.read_at == nil) ? [message.id: geometry.frame(in: .global)] : [:])
        })
    }

    @ViewBuilder private func messageActions(_ message: SpyderServerMessage, outgoing: Bool) -> some View {
        if chat.usesCandidateEvents && message.verified {
            let canInteract = nativeState?.privacy?.blocked == false && !nativeWorking
            Button { beginReply(message) } label: { Label(sidText("Ответить", "Reply", "Javob berish"), systemImage: "arrowshape.turn.up.left") }
                .disabled(!canInteract || sending || !draftRestored)
            if outgoing && message.hasAttachment != true {
                Button { if readable, matchesCurrentRow(message) { editText = message.text; editClient = SpyderMessengerDraftRetry(); editTarget = message } } label: { Label(sidText("Редактировать", "Edit", "Tahrirlash"), systemImage: "pencil") }
                    .disabled(!canInteract || connection != .ready)
            }
            if message.hasAttachment != true {
                Button { if readable, matchesCurrentRow(message) { forwardPeer = nil; forwardClient = SpyderMessengerDraftRetry(); forwardTarget = message } } label: { Label(sidText("Переслать текст", "Forward text", "Matnni yuborish"), systemImage: "arrowshape.turn.up.right") }
            }
            Menu(sidText("Реакция для обоих", "React in chat", "Suhbatda reaksiya bildirish")) { ForEach(SpyderChatReaction.choices, id: \.self) { emoji in
                Button(emoji) { reactNative(message, emoji: message.localReaction == emoji ? nil : emoji) }
            } }.disabled(!canInteract || connection != .ready)
            let pinned = nativeState?.pinned_message == message.id
            Button {
                guard readable, let epoch = runtimeEpoch, matchesCurrentRow(message) else { return }
                let next = pinned ? nil : message.id
                Task { _ = await chat.changeNativeState(peer: contact.id, change: .pinMessage(next), requiredEpoch: epoch) }
            } label: {
                let title = pinned ? sidText("Открепить у себя", "Unpin for me", "Mahkamlashni bekor qilish")
                                   : sidText("Закрепить у себя", "Pin for me", "O‘zimda mahkamlash")
                Label(title, systemImage: pinned ? "pin.slash" : "pin")
            }
            Button(role: .destructive) { if readable { hidingTarget = message } } label: { Label(sidText("Удалить у себя", "Delete for me", "Faqat menda o‘chirish"), systemImage: "trash") }
        }
        if !chat.usesCandidateEvents, message.verified, chat.activePersonaID != nil {
            Menu(sidText("Реакция для обоих", "React in chat", "Suhbatda reaksiya bildirish")) {
                ForEach(SpyderChatReaction.choices, id: \.self) { emoji in
                    Button(emoji) { publishReaction(message, emoji) }.disabled(sendingReaction)
                }
            }
        }
        if !chat.usesCandidateEvents && canMark(message) && reactionScope != nil {
            Menu(sidText("Моя отметка · локально", "Private reaction", "Shaxsiy belgi")) {
                ForEach(SpyderLocalChatReactions.choices, id: \.self) { emoji in
                    Button(emoji + (localReactions[message.id] == emoji ? sidText(" · снять", " · remove", " · olib tashlash") : "")) {
                        mark(message, emoji: emoji)
                    }
                }
            }
        }
        if message.verified {
            Button {
                guard readable, matchesCurrentRow(message) else { return }
                UIPasteboard.general.setItems([["public.utf8-plain-text": (chat.usesCandidateEvents ? message.text : SpyderMessengerHistoryView.safePreview(message))]],
                    options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            } label: { Label(sidText("Копировать", "Copy", "Nusxalash"), systemImage: "doc.on.doc") }
        }
    }

    private var personaPicker: some View {
        NavigationStack {
            List {
                Section { Text(sidText("Личности разделяют переписки.", "Each identity has its own conversations.", "Har bir ID uchun alohida suhbatlar.")).font(.footnote) }
                ForEach(chat.personaIDs, id: \.self) { id in
                    if let person = chat.personaSummary(id) {
                        Button(person.name + (id == chat.activePersonaID ? sidText(" · текущая", " · current", " · joriy") : "")) {
                            changingPersona = true
                            Task { _ = await chat.selectChatPersona(id, peer: contact); choosingPersona = false; changingPersona = false }
                        }.disabled(changingPersona)
                    }
                }
            }.navigationTitle(sidText("Личность в чате", "Chat identity", "Suhbatdagi ID"))
        }
    }
    private var securitySheet: some View {
        NavigationStack {
            List {
                Text(chat.peerFingerprints[contact.id] ?? sidText("Отпечаток будет доступен после получения ключей.", "The fingerprint will appear after the keys arrive.", "Kalitlar olingach, barmoq izi ko‘rinadi."))
                    .font(.footnote.monospaced()).textSelection(.enabled)
                Text(sidText("Сравни отпечаток с собеседником через независимый канал. Шифрование чата не подтверждает личность человека.", "Compare the fingerprint with the other person through an independent channel. Chat encryption does not verify their identity.", "Barmoq izini suhbatdoshingiz bilan boshqa kanal orqali solishtiring. Shifrlash shaxsni tasdiqlamaydi."))
                    .font(.footnote).foregroundStyle(.secondary)
            }.navigationTitle(sidText("Ключи собеседника", "Contact keys", "Suhbatdosh kalitlari"))
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(sidText("Готово", "Done", "Tayyor")) { showingSecurity = false } } }
        }
    }
    // A receipt can update while a context menu is open. Compare the
    // authenticated content and its revision, not transient delivery fields.
    private func matchesCurrentRow(_ message: SpyderServerMessage) -> Bool {
        guard let current = lookup(message.id), current.sender_id == message.sender_id,
              current.recipient_id == message.recipient_id, message.verified,
              current.editRevision == message.editRevision, current.nativeAttachment == message.nativeAttachment else { return false }
        return current.text.utf8.elementsEqual(message.text.utf8)
    }

    private func beginReply(_ message: SpyderServerMessage) {
        guard readable, draftRestored, !sending, message.verified, matchesCurrentRow(message),
              nativeState?.privacy?.blocked == false else { return }
        replyTarget = message.id
        composerFocused = true
    }

    private func performNative(_ message: SpyderServerMessage, _ action: SpyderChatStore.NativeAction) {
        guard readable, !nativeWorking, matchesCurrentRow(message), let epoch = runtimeEpoch else { return }
        nativeWorking = true
        Task {
            if await chat.nativeAction(peer: contact.id, message: message, action: action, requiredEpoch: epoch), case .hide = action, replyTarget == message.id { replyTarget = nil }
            nativeWorking = false
        }
    }
    private func reactNative(_ message: SpyderServerMessage, emoji: String?) {
        guard nativeState?.privacy?.blocked == false, connection == .ready else { return }
        let rev = message.localReactionRevision ?? 0
        guard rev < UInt64.max else { return }
        performNative(message, .reaction(emoji, rev + 1, UUID().uuidString.lowercased()))
    }
    private func commitEdit(_ message: SpyderServerMessage) {
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines), rev = message.editRevision ?? 0
        guard currentRuntime, !nativeWorking, rev < UInt64.max, scenePhase == .active, pageVisible, sectionActive, let epoch = runtimeEpoch, text != message.text else { if text == message.text { editTarget = nil }; return }
        nativeWorking = true; let id = editClient.identifier(for: text)
        Task { if await chat.nativeAction(peer: contact.id, message: message, action: .edit(text, rev + 1, id), requiredEpoch: epoch) { editTarget = nil; editText = "" }; nativeWorking = false }
    }
    private func forwardSheet(_ message: SpyderServerMessage) -> some View {
        NavigationStack {
            List {
                if let forwardError {
                    Text(forwardError).font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                ForEach(chat.contacts) { person in
                    Button { forward(message, to: person.id) } label: {
                        HStack {
                            Label(person.username ?? person.name, systemImage: "person.crop.circle")
                            Spacer()
                            if forwardPeer == person.id && forwardTask != nil { ProgressView() }
                        }.frame(minHeight: 44)
                    }.disabled(nativeWorking)
                }
            }
            .navigationTitle(sidText("Переслать текст", "Forward text", "Matnni yuborish"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sidText("Отмена", "Cancel", "Bekor qilish")) {
                        forwardTask?.cancel()
                        forwardTarget = nil
                    }.disabled(forwardCommitting)
                }
            }
        }.interactiveDismissDisabled(forwardCommitting)
    }
    private func forward(_ message: SpyderServerMessage, to peer: String) {
        guard currentRuntime, !nativeWorking, scenePhase == .active, pageVisible, sectionActive, isVisible,
              let epoch = runtimeEpoch, forwardTarget == message, matchesCurrentRow(message) else { return }
        if forwardPeer != peer { forwardClient = SpyderMessengerDraftRetry(); forwardPeer = peer }
        let id = forwardClient.identifier(for: message.text)
        nativeWorking = true
        forwardError = nil
        forwardTask = Task { @MainActor in
            defer { forwardCommitting = false; nativeWorking = false; forwardTask = nil }
            do {
                try await chat.establishCandidateSession(peer: peer, requiredEpoch: epoch)
                guard !Task.isCancelled, currentRuntime, scenePhase == .active, pageVisible, sectionActive, isVisible,
                      forwardTarget == message, forwardPeer == peer, matchesCurrentRow(message) else { return }
                forwardCommitting = true
                if await chat.sendMessage(to: peer, text: message.text, clientID: id, requiredEpoch: epoch) {
                    if forwardTarget == message { forwardTarget = nil }
                } else if currentRuntime && forwardTarget == message {
                    forwardError = sidText("Не удалось подтвердить отправку.", "Couldn’t confirm sending.", "Yuborishni tasdiqlab bo‘lmadi.")
                }
            } catch {
                if !Task.isCancelled, currentRuntime, forwardTarget == message {
                    forwardError = sidText("Нет связи с получателем. Выбери его снова, чтобы повторить.",
                                           "Can’t reach this contact. Select them again to retry.",
                                           "Qabul qiluvchi bilan aloqa yo‘q. Qayta urinish uchun uni yana tanlang.")
                }
            }
        }
    }
    private func stopTyping() {
        guard !chat.usesCandidateEvents || nativeState?.privacy?.blocked == false else { return }
        let epoch = runtimeEpoch
        Task { await chat.updateTyping(peer: contact.id, active: false, requiredEpoch: epoch) }
    }
    private func acknowledgeVisible() {
        guard readable, jump == nil, didInitialScroll, !layout.viewport.isEmpty,
              !chat.usesCandidateEvents || nativeState?.privacy?.blocked == false else { return }
        let ids = SpyderReadViewport.visibleIDs(frames: layout.incoming, viewport: layout.viewport)
        if ids != visibleIncoming { visibleIncoming = ids }
        guard ids != readCandidates else { return }
        readCandidates = ids
        visibleReadTask?.cancel()
        guard !ids.isEmpty else { return }
        let epoch = runtimeEpoch
        visibleReadTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled, readable, ids == readCandidates, jump == nil,
                  SpyderReadViewport.visibleIDs(frames: layout.incoming, viewport: layout.viewport) == ids,
                  !chat.usesCandidateEvents || nativeState?.privacy?.blocked == false else { return }
            // Native reactions are row fields, never parse arbitrary chat text as a receipt target.
            let events: [String] = chat.usesCandidateEvents ? [] : allMessages.filter {
                $0.verified && SpyderChatReaction.decode($0.text).map { ids.contains($0.target) } == true
            }.map(\.id)
            await chat.markRead(peer: contact.id, visibleIDs: ids.union(events), requiredEpoch: epoch)
            if !Task.isCancelled { readCandidates.removeAll() }
        }
    }
    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !text.isEmpty, readable else { return }
        if chat.usesCandidateEvents, connection == .preparing {
            guard let owner = chat.activePersonaID, let epoch = runtimeEpoch, connectionScope != nil else { return }
            pendingSend = SpyderFirstSendIntent(owner: owner, peer: contact.id, epoch: epoch, text: draft, reply: replyTarget)
            flushDraft()
            return
        }
        sending = true
        let epoch = runtimeEpoch
        if chat.usesCandidateEvents && epoch == nil { sending = false; return }
        let wasFocused = composerFocused
        let reply = chat.usesCandidateEvents ? replyTarget : nil
        let id = chat.usesCandidateEvents
            ? (restoredAttempt ?? candidateDraft.identifier(for: text + "\u{0}" + (reply ?? "")))
            : UUID().uuidString.lowercased()
        Task {
            if let epoch, chat.usesCandidateEvents {
                guard await chat.waitNativeState(peer: contact.id, epoch: epoch), readable,
                      nativeState?.privacy?.blocked == false, !Task.isCancelled else {
                    sending = false
                    if currentRuntime, nativeState?.privacy?.blocked == false { flushDraft() }
                    return
                }
            }
            let committed = await chat.sendMessage(to: contact.id, text: text, clientID: id, requiredEpoch: epoch, replyTo: reply, persistDraft: true)
            if currentRuntime, cleanDraft.utf8.elementsEqual(text.utf8), replyTarget == reply {
                if committed {
                    candidateDraft = SpyderMessengerDraftRetry()
                    sendNeedsRetry = false
                    draft = ""; replyTarget = nil; stopTyping()
                    if chat.usesCandidateEvents, nativeState == nil { await chat.refreshNativeState(peer: contact.id) }
                } else if chat.usesCandidateEvents {
                    sendNeedsRetry = true
                }
            }
            sending = false
            if wasFocused, readable, !voiceOver, nativeState?.privacy?.blocked == false {
                composerFocused = true
            }
        }
    }
}

private struct SpyderChatMessageFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}
private struct SpyderChatViewportKey: PreferenceKey {
    static var defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

private enum SpyderTimelineAnchor: Hashable { case bottom }
private struct SpyderChatBottomKey: PreferenceKey {
    static var defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}
