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
    @Environment(\.layoutDirection) private var direction
    @GestureState private var dragging = false
    @State private var topID: String?
    @State private var pageVisible = false
    @State private var draft = ""
    @State private var sending = false
    @State private var candidateDraft = SpyderMessengerDraftRetry()
    @State private var choosingPersona = false
    @State private var changingPersona = false
    @State private var showingSecurity = false
    @State private var showingSearch = false
    @State private var showingMediaComposer = false
    @State private var mediaMessage: SpyderServerMessage?
    @State private var searchTarget: String?
    @State private var bottomFrame = CGRect.zero
    @State private var didInitialScroll = false
    @State private var visibleReadTask: Task<Void, Never>?
    @State private var readCandidates = Set<String>()
    @State private var loadedOnce = false
    @State private var localReactions: [String: String] = [:]
    @State private var messageFrames: [String: CGRect] = [:]
    @State private var viewport = CGRect.zero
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
    @State private var forwardClient = SpyderMessengerDraftRetry()
    @State private var hidingTarget: SpyderServerMessage?
    @State private var draftRestored = false
    @State private var loadingOlder = false
    @State private var nativeWorking = false
    @State private var showingProfile = false
    private var nativeState: SpyderNativeWalletBackend.LocalState? { currentRuntime ? chat.nativeChatState[contact.id] : nil }
    private var pinnedMessage: SpyderServerMessage? { guard let id = nativeState?.pinned_message else { return nil }; return messages.first { $0.id == id && $0.verified } }
    private var replyPreview: SpyderServerMessage? { guard let id = replyTarget else { return nil }; return messages.first { $0.id == id && $0.verified } }
    private var draftKey: String { "\(chat.candidateMessageEpoch ?? -1):\(replyTarget ?? ""):\(draft):\(sending):\(draftRestored)" }
    private var peerAvatar: SpyderPersonaAvatar? { chat.contacts.first(where: { $0.id == contact.id })?.avatar }
    private var summary: SpyderConversationSummary? { chat.conversations.first(where: { $0.id == contact.id }) }
    private var cleanDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var draftFits: Bool { SpyderConversationPolicy.permitsDraft(cleanDraft) && SpyderConversationPolicy.canStoreDraft(draft) }
    private var canSend: Bool { currentRuntime && (!chat.usesCandidateEvents || (chat.candidateReady && draftRestored && nativeState?.privacy?.blocked == false)) && chat.encryptionReady && !sending && !changingPersona && !cleanDraft.isEmpty && draftFits }
    private var reactionScope: String? { SpyderMessengerFolderStore.key(persona: chat.activePersonaID, server: chat.serverAddress) }
    private var atBottom: Bool { !bottomFrame.isEmpty && !viewport.isEmpty && bottomFrame.minY <= viewport.maxY + 16 && bottomFrame.maxY >= viewport.minY - 16 }
    private var readable: Bool { currentRuntime && sectionActive && pageVisible && scenePhase == .active && isVisible && !choosingPersona && !showingSecurity && !showingSearch && !showingMediaComposer && mediaMessage == nil && editTarget == nil && forwardTarget == nil && hidingTarget == nil && !showingProfile }

    private var followsTail: Bool {
        SpyderConversationPolicy.followTail(readable: readable, nearEnd: atBottom,
                                            dragging: dragging, loadingEarlier: loadingOlder)
    }

    private func positionOnOpen(_ proxy: ScrollViewProxy) {
        guard currentRuntime, !didInitialScroll, !messages.isEmpty else { return }
        let saved = readingPositions?.position(peer: contact.id, epoch: runtimeEpoch)
        let target = SpyderConversationPolicy.anchor(requested: initialMessageID, saved: saved) { id in
            messages.contains { $0.id == id && $0.verified }
        }
        if let initialMessageID, target != initialMessageID, !loadedOnce { return }
        if let target { proxy.scrollTo(target, anchor: target == initialMessageID ? .center : .top) }
        else { proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom) }
        didInitialScroll = true
    }

    @ViewBuilder private func pinnedBar(_ proxy: ScrollViewProxy) -> some View {
        if chat.usesCandidateEvents, let pinnedMessage {
            Button { proxy.scrollTo(pinnedMessage.id, anchor: .center) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "pin.fill").accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Закреплено у вас").font(.caption.bold())
                        Text(pinnedMessage.text).font(.subheadline).lineLimit(1)
                    }
                    Spacer()
                }.padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: WalletTheme.Conversation.hitTarget)
                    .contentShape(Rectangle()).background(WalletTheme.surface)
            }.buttonStyle(.plain).foregroundStyle(WalletTheme.ink)
        }
    }

    private var conversationContent: some View {
        let history = messages
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    pinnedBar(proxy)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if chat.usesCandidateEvents && chat.nativeMoreHistory.contains(contact.id) {
                                Button {
                                    guard !loadingOlder else { return }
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
                                        else { Text("Загрузить ранние сообщения") }
                                    }.frame(minHeight: 44)
                                }.disabled(loadingOlder).accessibilityIdentifier("chat.older")
                            }
                            if !loadedOnce && messages.isEmpty {
                                ProgressView("Загружаем переписку…").padding(32)
                            } else if messages.isEmpty && !chat.connected {
                                ContentUnavailableView("Нет соединения", systemImage: "wifi.slash", description: Text("История появится после подключения к Spyder."))
                            } else if messages.isEmpty {
                                VStack(spacing: 10) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.title2.weight(.medium)).frame(width: 56, height: 56)
                                        .background(WalletTheme.surface, in: Circle())
                                    Text("Переписка с \(contact.name)").font(.headline)
                                    Text("Напиши первое сообщение.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                }.padding(.vertical, 45).padding(.horizontal, 25)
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
                    .scrollPosition(id: $topID, anchor: .top)
                    .accessibilityIdentifier("chat.history")
                    .simultaneousGesture(DragGesture(minimumDistance: 3).updating($dragging) { _, value, _ in value = true })
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: SpyderChatViewportKey.self, value: geometry.frame(in: .global))
                    })
                    .onPreferenceChange(SpyderChatViewportKey.self) { next in
                        let keepEnd = followsTail && !viewport.isEmpty && next.height < viewport.height
                        viewport = next
                        if keepEnd { proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom) }
                        acknowledgeVisible()
                    }
                    .onPreferenceChange(SpyderChatMessageFramesKey.self) { messageFrames = $0; acknowledgeVisible() }
                    .scrollDismissesKeyboard(.interactively)
                    .onPreferenceChange(SpyderChatBottomKey.self) { bottomFrame = $0 }
                    .onAppear { positionOnOpen(proxy) }
                    .onChange(of: loadedOnce) { _, loaded in if loaded { positionOnOpen(proxy) } }
                    .onChange(of: history.last?.id) { old, id in
                        guard id != nil else { didInitialScroll = false; return }
                        if !didInitialScroll { positionOnOpen(proxy); return }
                        guard followsTail, let old, history.dropLast().last?.id == old ||
                                history.contains(where: { $0.id == old }) else { return }
                        withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion)) {
                            proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if didInitialScroll && !atBottom && !messages.isEmpty {
                            Button {
                                withAnimation(WalletTheme.Conversation.interaction(reduced: reduceMotion)) {
                                    proxy.scrollTo(SpyderTimelineAnchor.bottom, anchor: .bottom)
                                }
                            } label: {
                                Image(systemName: "chevron.down").font(.body.weight(.semibold))
                                    .frame(width: 44, height: 44)
                            }.buttonStyle(.plain).spyderControlGlass()
                                .accessibilityLabel("К последним сообщениям").accessibilityIdentifier("chat.latest")
                                .padding(12)
                        }
                    }
                }
                .sheet(isPresented: $showingSearch, onDismiss: {
                    if let target = searchTarget, messages.contains(where: { $0.id == target && $0.verified }) {
                        proxy.scrollTo(target, anchor: .center)
                    }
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
                        SpyderProfileAvatarView(motion: peerAvatar?.motion ?? .quiet,
                            accent: peerAvatar?.color ?? .blue, diameter: 32,
                            seed: peerAvatar?.seed ?? "")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(contact.name).font(.subheadline.bold()).lineLimit(1)
                            Text(nativeState?.privacy?.blocked == true ? sidText("Заблокировано", "Blocked") : (summary?.typing == true ? sidText("печатает…", "typing…", "yozmoqda…") : (summary?.online == true ? sidText("В сети", "Online", "Onlayn") : (chat.encryptionReady ? sidText("Личный чат", "Direct chat", "Shaxsiy chat") : sidText("Подготовка ключей", "Preparing keys", "Kalitlar tayyorlanmoqda")))))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle()).foregroundStyle(WalletTheme.ink)
                }.buttonStyle(.plain).accessibilityHint("Открыть профиль собеседника")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { openSearch() } label: {
                    Image(systemName: "magnifyingglass").frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("Поиск в переписке")
            }
        }
    }

    private var presentedContent: some View {
        conversationContent
        .sheet(isPresented: $showingProfile) {
            NavigationStack { List {
                Section { Text(contact.name).font(.title2.bold()); Text(contact.handle).textSelection(.enabled) }
                Section { Text(sidText("Идентификатор собеседника", "Contact ID", "Suhbatdosh ID raqami")); Text(contact.id).font(.caption.monospaced()).textSelection(.enabled) }
                if chat.usesCandidateEvents { SpiderContactPrivacyControls(peer: contact.id) }
            }.navigationTitle("Профиль собеседника").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showingProfile = false } } } }
        }
        .sheet(item: $editTarget) { message in
            NavigationStack {
                Form { TextField("Сообщение…", text: $editText, axis: .vertical).lineLimit(3...8) }
                    .navigationTitle("Редактировать")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { editTarget = nil } }; ToolbarItem(placement: .confirmationAction) {
                        Button("Сохранить") { commitEdit(message) }.disabled(nativeWorking || editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editText.count > 2000 || editText.utf8.count > 10000)
                    } }
            }.interactiveDismissDisabled(nativeWorking)
        }
        .sheet(item: $forwardTarget) { message in
            NavigationStack {
                List(chat.contacts) { person in
                    Button { forward(message, to: person.id) } label: { Label(person.username ?? person.name, systemImage: "person.crop.circle") }.disabled(nativeWorking)
                }.navigationTitle("Переслать текст").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { forwardTarget = nil }.disabled(nativeWorking) } }
            }.interactiveDismissDisabled(nativeWorking)
        }
        .confirmationDialog("Удалить сообщение у себя?", isPresented: Binding(get: { hidingTarget != nil }, set: { if !$0 { hidingTarget = nil } }), titleVisibility: .visible, presenting: hidingTarget) { message in
            Button("Удалить у себя", role: .destructive) { hidingTarget = nil; performNative(message, .hide) }
            Button("Отмена", role: .cancel) { hidingTarget = nil }
        } message: { _ in Text("Сообщение исчезнет из вашей истории. Копия собеседника не удаляется.") }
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
            await chat.loadMessages(peer: contact.id)
            if chat.usesCandidateEvents && !draftRestored {
                await chat.refreshNativeState(peer: contact.id)
                guard !Task.isCancelled, currentRuntime else { return }
                if !draftRestored, let state = nativeState { draft = state.draft; replyTarget = state.draft_reply; draftRestored = true }
            }
            guard !Task.isCancelled, currentRuntime else { return }
            loadedOnce = true
            await chat.loadConversationSummaries()
            acknowledgeVisible()
            if chat.usesCandidateEvents {
                // New engine publishes local journal changes; no HTTP polling.
                for await _ in chat.candidateChanges() {
                    guard !Task.isCancelled, currentRuntime, sectionActive, pageVisible, scenePhase == .active, isVisible else { break }
                    await chat.loadMessages(peer: contact.id)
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
        .task(id: draftKey) {
            guard chat.usesCandidateEvents, draftRestored, readable, !sending, let epoch = runtimeEpoch else { return }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard !Task.isCancelled, readable, !sending, SpyderConversationPolicy.canStoreDraft(draft) else { return }
            if nativeState?.draft != draft || nativeState?.draft_reply != replyTarget {
                _ = await chat.changeNativeState(peer: contact.id, change: .draft(draft, replyTarget), requiredEpoch: epoch)
            }
        }
        .task(id: "typing-\(chat.candidateMessageEpoch ?? -1)-\(readable)-\(!draft.isEmpty)") {
            guard chat.usesCandidateEvents, readable, !draft.isEmpty, let epoch = runtimeEpoch else { return }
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
        .onChange(of: replyTarget) { _, _ in candidateDraft = SpyderMessengerDraftRetry() }
        .sensoryFeedback(.selection, trigger: replyTarget) { _, next in next != nil && composerFocused && readable }
        .onChange(of: draft) { _, value in
            if chat.usesCandidateEvents { candidateDraft.changed(to: value.trimmingCharacters(in: .whitespacesAndNewlines) + "\u{0}" + (replyTarget ?? "")) }
            guard readable else { return }
            if value.isEmpty || Date().timeIntervalSince(lastTypingAt) > 2 {
                lastTypingAt = Date()
                let epoch = runtimeEpoch
                Task { await chat.updateTyping(peer: contact.id, active: !value.isEmpty, requiredEpoch: epoch) }
            }
        }
        .onChange(of: readable) { _, value in
            if !value { visibleReadTask?.cancel(); readCandidates.removeAll(); if pageVisible { flushDraft() } }
            else { acknowledgeVisible() }
        }
        .onChange(of: showingSearch) { _, active in if active { stopTyping() } }
        .onAppear { pageVisible = true; reloadLocalReactions() }
        .onChange(of: reactionScope) { _, _ in reloadLocalReactions() }
        .onDisappear {
            visibleReadTask?.cancel()
            readCandidates.removeAll()
            if currentRuntime, didInitialScroll, !viewport.isEmpty {
                readingPositions?.save(atBottom ? nil : topID, peer: contact.id, epoch: runtimeEpoch)
            }
            if readable { flushDraft() }
            pageVisible = false; stopTyping()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { stopTyping(); showingSearch = false; searchTarget = nil; localReactions = [:]; mediaMessage = nil; editTarget = nil; editText = ""; forwardTarget = nil; hidingTarget = nil; showingProfile = false }
            else { reloadLocalReactions() }
        }
        .onChange(of: sectionActive) { _, active in if !active { stopTyping(); mediaMessage = nil; showingMediaComposer = false } }
        .onChange(of: isVisible) { _, active in if !active { stopTyping() } }
        .alert("Spyder", isPresented: Binding(get: { chat.errorMessage != nil }, set: { if !$0 { chat.errorMessage = nil } })) {
            Button("Закрыть", role: .cancel) { chat.errorMessage = nil }
        } message: { Text(chat.errorMessage ?? "") }
    }

    private func flushDraft() {
        guard chat.usesCandidateEvents, currentRuntime, draftRestored, !sending, let epoch = runtimeEpoch,
              SpyderConversationPolicy.canStoreDraft(draft),
              nativeState?.draft != draft || nativeState?.draft_reply != replyTarget else { return }
        let text = draft, reply = replyTarget
        Task { @MainActor in
            guard currentRuntime, !sending, draft == text, replyTarget == reply else { return }
            _ = await chat.changeNativeState(peer: contact.id, change: .draft(text, reply), requiredEpoch: epoch)
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if chat.usesCandidateEvents && !draftRestored && loadedOnce {
                Button("Загрузить черновик") { Task { await chat.refreshNativeState(peer: contact.id) } }.font(.footnote).frame(minHeight: 44)
            }
            if chat.usesCandidateEvents, replyTarget != nil {
                HStack { Image(systemName: "arrowshape.turn.up.left"); VStack(alignment: .leading) { Text("Ответ").font(.caption.bold()); Text(replyPreview?.text ?? "Сообщение вне загруженной истории").lineLimit(1) }; Spacer(); Button { self.replyTarget = nil } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Отменить ответ").disabled(sending) }
                    .padding(.horizontal, 16).background(WalletTheme.surface)
            }
            if !SpyderConversationPolicy.canStoreDraft(draft) {
                Text(sidText("Черновик слишком большой и не сохранится. Сократи текст.", "Draft too long to save. Shorten it.", "Qoralama saqlash uchun juda uzun. Matnni qisqartiring."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary).padding(.horizontal, 12)
            } else if !draftFits {
                Text("Сообщение слишком длинное: максимум 2000 символов и 10 КБ текста.")
                    .font(.caption).foregroundStyle(WalletTheme.secondary).padding(.horizontal, 12)
            } else if !chat.encryptionReady {
                Text("Ожидаем готовность ключей шифрования").font(.caption).foregroundStyle(WalletTheme.secondary)
            }
            if chat.usesCandidateEvents && nativeState?.privacy?.blocked == true {
                Text(sidText("Переписка заблокирована на этом устройстве. Открой профиль для разблокировки.", "This conversation is blocked on this device. Open the profile to unblock it.")).font(.footnote).foregroundStyle(WalletTheme.secondary).padding(14)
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
                }.spyderControlGlass().disabled(!chat.candidateReady || !draftRestored || sending || nativeState?.privacy?.blocked != false).accessibilityLabel("Вложения").accessibilityIdentifier("chat.attach")
            } else { Menu {
                Button { composerFocused = false; showingMediaComposer = true } label: { Label("Фото, видео, голосовое, файл", systemImage: "paperclip") }.disabled(!chat.encryptionReady)
                Button { openSearch() } label: { Label("Поиск в переписке", systemImage: "magnifyingglass") }
                Button(action: onOpenContact) { Label("Профиль собеседника", systemImage: "person.crop.circle") }
                Button { choosingPersona = true } label: { Label("Личность: " + chat.myName, systemImage: "person.crop.circle.badge.checkmark") }
                Button { showingSecurity = true } label: { Label("Проверить ключи", systemImage: "lock.shield") }
            } label: {
                Image(systemName: "plus").font(.body.weight(.medium)).frame(width: 44, height: 44)
                    
            }.spyderControlGlass().accessibilityLabel("Другие действия в чате") }
            TextField("Сообщение…", text: $draft, axis: .vertical)
                .font(.body).lineLimit(1...(typeSize.isAccessibilitySize ? 3 : 5)).focused($composerFocused)
                .submitLabel(.return)
                .accessibilityLabel("Сообщение").accessibilityIdentifier("chat.composer")
                .disabled(chat.usesCandidateEvents && (sending || !draftRestored))
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            Button(action: send) {
                Group { if sending { ProgressView().tint(.white) } else { Image(systemName: "arrow.up").font(.headline) } }
                    .foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(canSend ? WalletTheme.accent : Color.gray, in: Circle())
            }.buttonStyle(.plain).disabled(!canSend)
                .accessibilityLabel("Отправить сообщение").accessibilityIdentifier("chat.send")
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
        guard readable, let reactionScope, canMark(message), messages.contains(message) else { return }
        localReactions = SpyderLocalChatReactions.toggle(peer: contact.id, messageID: message.id, emoji: emoji, persona: reactionScope)
    }

    private func publishReaction(_ message: SpyderServerMessage, _ emoji: String) {
        guard readable, !sendingReaction, message.verified, messages.contains(message), let owner = chat.activePersonaID else { return }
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
            previous?.sender_id == message.sender_id && previous?.verified == true && message.verified && message.replyTo == nil)
        return VStack(spacing: 0) {
            if let date, before.map({ !Calendar.current.isDate($0, inSameDayAs: date) }) ?? true {
                dayHeader(date)
            }
            messageRow(message, date: date, grouped: grouped)
                .padding(.top, grouped ? 3 : 10)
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
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Ответ").font(.caption.bold())
                            Text(messages.first { $0.id == reply && $0.verified }?.text ?? "Сообщение вне загруженной истории").font(.caption).lineLimit(2)
                        }.padding(6).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if message.verified, let info = message.nativeAttachment, info.valid {
                        Button { guard readable else { return }; mediaMessage = message } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(info.filename, systemImage: info.kind == "photo" ? "photo" : info.kind == "video" ? "video" : info.kind == "voice" ? "waveform" : "doc").lineLimit(2)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(info.bytes), countStyle: .file)).font(.caption2)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Открыть вложение " + info.filename)
                        if message.text != info.filename && !message.text.isEmpty { Text(message.text).font(.body).textSelection(.enabled) }
                    } else {
                        Text(message.verified ? message.text : "Сообщение не подтверждено").font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                } else if message.verified, let attachment = SpyderChatAttachment.decode(message.text) {
                    Button { guard readable else { return }; mediaMessage = message } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(attachment.kind.title, systemImage: attachment.kind.icon).font(.subheadline.weight(.semibold))
                            Text(attachment.name).lineLimit(2)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.count), countStyle: .file)).font(.caption2)
                        }
                    }.buttonStyle(.plain).accessibilityLabel("Открыть вложение " + attachment.name)
                } else {
                    Text(message.verified ? message.text : "Сообщение не подтверждено").font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !chat.usesCandidateEvents, canMark(message), let emoji = localReactions[message.id] {
                    Text(emoji + " · Только у вас").font(.caption2)
                        .foregroundStyle(darkBubble ? Color.white.opacity(0.85) : WalletTheme.secondary)
                        .accessibilityLabel("Локальная отметка " + emoji + ". Собеседник её не видит.")
                }
                if !chat.usesCandidateEvents, let reactions = syncedReactions[message.id], !reactions.isEmpty {
                    Text(reactions.values.sorted().joined(separator: " ")).font(.subheadline)
                        .accessibilityLabel("Реакции участников: " + reactions.values.sorted().joined(separator: " "))
                }
                if chat.usesCandidateEvents {
                    let reactions = [message.localReaction, message.remoteReaction].compactMap { $0 }
                    if !reactions.isEmpty { Text(reactions.joined(separator: " ")).font(.subheadline).accessibilityLabel("Реакции участников: " + reactions.joined(separator: " ")) }
                }
                HStack(spacing: 5) {
                    if (message.editRevision ?? 0) > 0 { Text("изменено").font(.caption2) }
                    if let date {
                        Text(date, style: .time).font(WalletTheme.Conversation.metadata)
                            .foregroundStyle(darkBubble ? WalletTheme.Conversation.secondaryOnOutgoing : WalletTheme.secondary)
                    }
                    if outgoing && message.verified {
                        SpyderReceiptMark(state: SpyderMessageReceipt(deliveredAt: message.delivered_at, readAt: message.read_at, queued: message.queued == true), accent: darkBubble ? .white : WalletTheme.ink)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(darkBubble ? WalletTheme.Conversation.onOutgoing : WalletTheme.ink)
            .background(darkBubble ? WalletTheme.Conversation.outgoing : WalletTheme.surface, in: bubbleShape)
            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { value in
                guard chat.usesCandidateEvents, readable, message.verified, draftRestored, !sending,
                      (direction == .rightToLeft ? -value.translation.width : value.translation.width) > 65, abs(value.translation.width) > abs(value.translation.height) * 2 else { return }
                beginReply(message)
            })
            .contextMenu {
                if chat.usesCandidateEvents && message.verified {
                    Button { beginReply(message) } label: { Label("Ответить", systemImage: "arrowshape.turn.up.left") }
                    if outgoing && message.hasAttachment != true {
                        Button { if readable { editText = message.text; editClient = SpyderMessengerDraftRetry(); editTarget = message } } label: { Label("Редактировать", systemImage: "pencil") }
                    }
                    if message.hasAttachment != true {
                        Button { if readable { forwardPeer = nil; forwardClient = SpyderMessengerDraftRetry(); forwardTarget = message } } label: { Label("Переслать текст", systemImage: "arrowshape.turn.up.right") }
                    }
                    Menu("Реакция для обоих") { ForEach(SpyderChatReaction.choices, id: \.self) { emoji in
                        Button(emoji) { reactNative(message, emoji: message.localReaction == emoji ? nil : emoji) }
                    } }
                    Button { if readable, let epoch = runtimeEpoch { let next = nativeState?.pinned_message == message.id ? nil : message.id; Task { _ = await chat.changeNativeState(peer: contact.id, change: .pinMessage(next), requiredEpoch: epoch) } } } label: { Label(nativeState?.pinned_message == message.id ? "Открепить у себя" : "Закрепить у себя", systemImage: "pin") }
                    Button(role: .destructive) { if readable { hidingTarget = message } } label: { Label("Удалить у себя", systemImage: "trash") }
                }
                if !chat.usesCandidateEvents, message.verified, chat.activePersonaID != nil {
                    Menu("Реакция для обоих") {
                        ForEach(SpyderChatReaction.choices, id: \.self) { emoji in
                            Button(emoji) { publishReaction(message, emoji) }.disabled(sendingReaction)
                        }
                    }
                }
                if !chat.usesCandidateEvents && canMark(message) && reactionScope != nil {
                    Menu("Моя отметка · локально") {
                        ForEach(SpyderLocalChatReactions.choices, id: \.self) { emoji in
                            Button(emoji + (localReactions[message.id] == emoji ? " · снять" : "")) {
                                mark(message, emoji: emoji)
                            }
                        }
                    }
                }
                if message.verified {
                    Button {
                        guard readable, messages.contains(message) else { return }
                        UIPasteboard.general.setItems([["public.utf8-plain-text": (chat.usesCandidateEvents ? message.text : SpyderMessengerHistoryView.safePreview(message))]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                    } label: { Label("Копировать", systemImage: "doc.on.doc") }
                }
            }
            if !outgoing { Spacer(minLength: typeSize.isAccessibilitySize ? 8 : 44) }
        }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: SpyderChatMessageFramesKey.self,
                value: !outgoing && message.verified ? [message.id: geometry.frame(in: .global)] : [:])
        })
    }

    private var personaPicker: some View {
        NavigationStack {
            List {
                Section { Text("Личности разделяют переписки.").font(.footnote) }
                ForEach(chat.personaIDs, id: \.self) { id in
                    if let person = chat.personaSummary(id) {
                        Button(person.name + (id == chat.activePersonaID ? " · текущая" : "")) {
                            changingPersona = true
                            Task { _ = await chat.selectChatPersona(id, peer: contact); choosingPersona = false; changingPersona = false }
                        }.disabled(changingPersona)
                    }
                }
            }.navigationTitle("Личность в чате")
        }
    }
    private var securitySheet: some View {
        NavigationStack {
            List {
                Text(chat.peerFingerprints[contact.id] ?? "Отпечаток будет доступен после получения ключей.")
                    .font(.footnote.monospaced()).textSelection(.enabled)
                Text("Сравни отпечаток с собеседником через независимый канал. Шифрование чата не подтверждает личность человека.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.navigationTitle("Ключи собеседника")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showingSecurity = false } } }
        }
    }
    private func beginReply(_ message: SpyderServerMessage) {
        guard readable, draftRestored, !sending, message.verified, messages.contains(message),
              nativeState?.privacy?.blocked == false else { return }
        replyTarget = message.id
        composerFocused = true
    }

    private func performNative(_ message: SpyderServerMessage, _ action: SpyderChatStore.NativeAction) {
        guard readable, !nativeWorking, let epoch = runtimeEpoch else { return }; nativeWorking = true
        Task {
            if await chat.nativeAction(peer: contact.id, message: message, action: action, requiredEpoch: epoch), case .hide = action, replyTarget == message.id { replyTarget = nil }
            nativeWorking = false
        }
    }
    private func reactNative(_ message: SpyderServerMessage, emoji: String?) {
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
    private func forward(_ message: SpyderServerMessage, to peer: String) {
        guard currentRuntime, !nativeWorking, scenePhase == .active, pageVisible, sectionActive, let epoch = runtimeEpoch, messages.contains(message) else { return }
        if forwardPeer != peer { forwardClient = SpyderMessengerDraftRetry(); forwardPeer = peer }
        let id = forwardClient.identifier(for: message.text); nativeWorking = true
        Task { if await chat.sendMessage(to: peer, text: message.text, clientID: id, requiredEpoch: epoch) { forwardTarget = nil }; nativeWorking = false }
    }
    private func stopTyping() {
        let epoch = runtimeEpoch
        Task { await chat.updateTyping(peer: contact.id, active: false, requiredEpoch: epoch) }
    }
    private func acknowledgeVisible() {
        guard readable, !viewport.isEmpty else { return }
        let ids = SpyderReadViewport.visibleIDs(frames: messageFrames, viewport: viewport)
        guard ids != readCandidates else { return }
        readCandidates = ids
        visibleReadTask?.cancel()
        guard !ids.isEmpty else { return }
        let epoch = runtimeEpoch
        visibleReadTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled, readable, ids == readCandidates else { return }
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
        guard canSend, !text.isEmpty else { return }
        sending = true
        let epoch = runtimeEpoch
        if chat.usesCandidateEvents && epoch == nil { sending = false; return }
        let reply = chat.usesCandidateEvents ? replyTarget : nil
        let id = chat.usesCandidateEvents ? candidateDraft.identifier(for: text + "\u{0}" + (reply ?? "")) : UUID().uuidString.lowercased()
        Task {
            if let epoch, chat.usesCandidateEvents, !(await chat.waitNativeState(peer: contact.id, epoch: epoch)) { sending = false; return }
            if await chat.sendMessage(to: contact.id, text: text, clientID: id, requiredEpoch: epoch, replyTo: reply, persistDraft: true), currentRuntime {
                if draft.trimmingCharacters(in: .whitespacesAndNewlines).utf8.elementsEqual(text.utf8) && replyTarget == reply {
                    candidateDraft = SpyderMessengerDraftRetry(); draft = ""; replyTarget = nil; stopTyping()
                    if chat.usesCandidateEvents { await chat.refreshNativeState(peer: contact.id) }
                }
            }
            sending = false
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
