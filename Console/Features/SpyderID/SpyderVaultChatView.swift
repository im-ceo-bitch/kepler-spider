import SwiftUI
import NativeComposerKit
import AVFoundation
import PDFKit
import UIKit

/// Chat-first local capture and retrieval. The transcript never echoes a credential.
@MainActor struct SpyderVaultChatView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var voice = PassSpeech()
    @State private var draft = ""
    @State private var attachments: [ComposerAttachment] = []
    @State private var model = 0
    @State private var focused = false
    @State private var locale = "ru-RU"
    @State private var pending: PassChatCapture.Account?
    @State private var turns: [Turn] = []
    @State private var voiceJob: Task<Void, Never>?
    @State private var geminiJob: Task<Void, Never>?
    @State private var settings = false
    @State private var modelSettings = false
    @State private var protectedEntry = false
    @State private var restrictedPrompt = false
    @State private var processing = false
    @State private var captureJob: Task<Void, Never>?
    @State private var proposedRecord: SpyderIDRecord?
    @State private var proposedOCR = false
    @State private var proposalVisible = false
    @State private var showQuickCapture = false
    @State private var pendingProject: String?
    @State private var proposedReplacement: SpyderIDRecord?
    @State private var proposalPartial = false
    let root: Bool
    private let onLock: () -> Void
    private let initialMode: PassQuickMode
    init(initialMode: PassQuickMode = .search, root: Bool = false, onLock: @escaping () -> Void = {}) { self.initialMode = initialMode; self.root = root; self.onLock = onLock }

    private struct Turn: Identifiable {
        let id = UUID()
        var request: String
        var reply: String
        var records: [UUID] = []
    }
    var body: some View {
        NativeComposerHost(focused: focused) {
            conversation
        } composer: { composer } bottomBar: { EmptyView() }
        .navigationTitle(root ? "" : "Spider Pass").navigationBarTitleDisplayMode(.inline)
        .toolbar(root ? .hidden : .visible, for: .navigationBar)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { if !root { chatMenu } } }
        .sheet(isPresented: $settings) { NavigationStack { PassGeminiSettingsView() }.spyderNativeSheetChrome() }
        .sheet(isPresented: $modelSettings) { NavigationStack { PassModelSettingsView() }.spyderNativeSheetChrome() }
        .sheet(isPresented: $showQuickCapture) { PassQuickCaptureSheet().environmentObject(store).spyderNativeSheetChrome() }
        .sheet(isPresented: $protectedEntry) { NavigationStack { protectedEditor }.spyderNativeSheetChrome() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onChange(of: store.unlocked) { _, open in if !open { clear() } }
        .onDisappear { clearTransient() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in voiceJob?.cancel(); voice.cancel() }
    }
    private var chatMenu: some View {
        Menu {
            Button("Gemini API") { settings = true }
            Button(sidText("Локальный интеллект", "Local intelligence")) { modelSettings = true }
            Menu(sidText("Язык голоса", "Voice language")) {
                Button("Русский") { locale = "ru-RU" }
                Button("English") { locale = "en-US" }
                Button("O‘zbekcha") { locale = "uz-UZ" }
            }
            Button(sidText("Защищённый ввод ключа", "Protected key entry")) { protectedEntry = true }
        } label: { Image(systemName: "ellipsis.circle") }
        .accessibilityLabel(sidText("Настройки интеллекта", "Intelligence settings"))
    }
    private var protectedEditor: some View {
        PassProtectedSecretEntry { title, value in
            var record = SpyderIDRecord(kind: .notes); record.title = title; record.note = value
            record.privateNote = true; record.categoryLabel = "Crypto recovery"
            try store.save(record)
            add(sidText("Защищённый ключ", "Protected key"), sidText("Сохранено в Spider Pass.", "Saved in Spider Pass."), ids: [record.id])
            restrictedPrompt = false; protectedEntry = false
        }.environmentObject(store)
    }
    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if root { SpyderRootHeader(title: "Spider Pass"); rootActions }
                    if turns.isEmpty { welcome }
                    if root && turns.isEmpty { libraryLinks }
                    ForEach(turns) { turn in turnView(turn) }
                    if processing { HStack { ProgressView(); Text(sidText("Обрабатываю локально…", "Processing on device…")) }.font(.footnote) }
                    if let proposal = proposedRecord { proposalView(proposal) }
                    if restrictedPrompt { Button(sidText("Открыть защищённый ввод", "Open protected entry")) { protectedEntry = true }.buttonStyle(SpyderActionButtonStyle(.primary)) }
                    if pending != nil { Button(sidText("Отменить сохранение", "Cancel capture")) { pending = nil; pendingProject = nil; draft = "" }.font(.footnote).foregroundStyle(WalletTheme.secondary) }
                    if voice.listening || voice.pending || !voice.transcript.isEmpty || voice.error != nil { voicePanel }
                    Color.clear.frame(height: 1).id("pass-chat-bottom")
                }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }.background(WalletTheme.canvas)
            .onChange(of: turns.count) { _, _ in withAnimation { proxy.scrollTo("pass-chat-bottom", anchor: .bottom) } }
        }
    }
    private var rootActions: some View {
        HStack(spacing: 14) {
            NavigationLink(value: SIDVaultRoute.library) { Label(sidText("Библиотека", "Library"), systemImage: "square.grid.2x2") }
            Spacer()
            Button { showQuickCapture = true } label: { Image(systemName: "plus").frame(width: 44, height: 44) }.accessibilityLabel(sidText("Быстро сохранить", "Quick capture"))
            chatMenu.frame(minWidth: 44, minHeight: 44)
            Button(action: onLock) { Image(systemName: "lock").frame(width: 44, height: 44) }.accessibilityLabel(sidText("Заблокировать", "Lock"))
        }.font(.subheadline).foregroundStyle(WalletTheme.ink)
    }
    private var libraryLinks: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            rootLink(sidText("Пароли", "Passwords"), symbol: "key.horizontal", route: .catalog(.passwords))
            rootLink(sidText("Документы", "Documents"), symbol: "doc.text", route: .catalog(.documents))
            rootLink(sidText("Все данные", "All data"), symbol: "folder", route: .catalog(nil))
            rootLink(sidText("Резервные копии", "Backups"), symbol: "externaldrive", route: .data)
#if SPY_EXPERIMENTAL
            rootLink(sidText("SPY-файлы", "SPY files"), symbol: "doc.badge.lock", route: .spyFiles)
#endif
        }
    }
    private func rootLink(_ title: String, symbol: String, route: SIDVaultRoute) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol).font(.title2)
                Text(title).font(.headline)
            }.frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
                .padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain)
    }
    private var welcome: some View {
        VStack(spacing: 12) {
            SpyderSpiderLogo().frame(width: 48, height: 48)
            Text(sidText("Что сохраним сегодня?", "What shall we save today?")).font(.largeTitle.bold()).multilineTextAlignment(.center)
            Text(sidText("Напиши, скажи или прикрепи файл. Я помогу сохранить и найти твои данные.", "Type, speak or attach a file. I can help save and retrieve your data.")).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
            Label(sidText("Локальная обработка · защищено", "On-device processing · protected"), systemImage: "lock.shield").font(.footnote).foregroundStyle(WalletTheme.secondary)
            Text(PassLocalPlanner.status).font(.caption).foregroundStyle(WalletTheme.secondary)
        }.frame(maxWidth: .infinity).padding(.vertical, 24)
    }
    private func proposalView(_ item: SpyderIDRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(item.title, systemImage: item.kind.symbol).font(.headline)
            Text(proposedOCR ? sidText("Проверь распознанный секрет перед сохранением.", "Check the recognized secret before saving.") : sidText("Похожая запись уже существует. Обновить её или сохранить отдельно?", "A matching item exists. Update it or save separately?")).font(.subheadline)
            if !item.username.isEmpty { Text(item.username).privacySensitive() }
            if proposedOCR {
                let field = Binding<String>(get: {
                    guard let value = proposedRecord else { return "" }
                    return value.kind == .passwords ? value.password : value.note
                }, set: { value in
                    if proposedRecord?.kind == .passwords { proposedRecord?.password = value }
                    else { proposedRecord?.note = value }
                })
                HStack {
                    if proposalVisible { NativePrivateField(sidText("Секрет", "Secret"), text: field).privacySensitive() }
                    else { SecureField(sidText("Секрет", "Secret"), text: field).autocorrectionDisabled().textInputAutocapitalization(.never) }
                    Button { proposalVisible.toggle() } label: { Image(systemName: proposalVisible ? "eye.slash" : "eye").frame(width: 44, height: 44) }.accessibilityLabel(sidText("Показать или скрыть ввод", "Show or hide entry"))
                }
            }
            if proposedReplacement != nil {
                Button(sidText("Обновить запись", "Update item")) { commitProposal(replace: true) }.buttonStyle(SpyderActionButtonStyle(.primary))
            }
            Button(proposedReplacement == nil ? sidText("Сохранить", "Save") : sidText("Сохранить отдельно", "Save separately")) { commitProposal(replace: false) }.buttonStyle(SpyderActionButtonStyle(proposedReplacement == nil ? .primary : .secondary)).disabled(proposedOCR && (item.kind == .passwords ? (proposedRecord?.password.isEmpty ?? true) : (proposedRecord?.note.isEmpty ?? true)))
            Button(sidText("Отмена", "Cancel")) { clearProposal() }.font(.subheadline)
        }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
    }
    private func clearProposal() { proposedRecord = nil; proposedReplacement = nil; proposedOCR = false; proposalVisible = false; proposalPartial = false }
    private func commitProposal(replace: Bool) {
        guard var record = proposedRecord, store.unlocked, phase == .active else { return }
        if replace, let old = proposedReplacement {
            record.id = old.id; record.modified = old.modified
            // Preserve unrelated data and previous original if no new attachment was supplied.
            if record.fileData == nil { record.fileData = old.fileData; record.fileName = old.fileName }
            record.note = old.note; record.searchDescription = record.searchDescription ?? old.searchDescription
        }
        save(record, replacingExisting: replace, partial: proposalPartial)
    }
    private func turnView(_ turn: Turn) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Spacer(minLength: 36); Text(turn.request).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 20)) }
            HStack(alignment: .top, spacing: 10) {
                SpyderSpiderLogo().frame(width: 25, height: 25)
                Text(turn.reply).frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(turn.records, id: \.self) { id in
                if let item = store.records.first(where: { $0.id == id }) { recordCard(item) }
            }
        }
    }
    private func recordCard(_ item: SpyderIDRecord) -> some View {
        NavigationLink(value: SIDVaultRoute.record(item.id)) {
            HStack(spacing: 14) {
                Image(systemName: item.kind.symbol).font(.title2).foregroundStyle(WalletTheme.accentText)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline)
                    Text(item.categoryLabel ?? item.kind.title).font(.caption).foregroundStyle(WalletTheme.secondary)
                    if item.kind == .passwords { Text("••••••••").font(.caption) }
                }
                Spacer(); Image(systemName: "lock").foregroundStyle(WalletTheme.secondary)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
        }.buttonStyle(.plain)
    }
    private var voicePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(voice.listening ? sidText("Слушаю локально…", "Listening on device…") : sidText("Голосовой ввод", "Voice input"), systemImage: "waveform").font(.headline)
            if voice.pending { ProgressView() }
            if !voice.transcript.isEmpty { Text(voice.transcript).textSelection(.disabled).privacySensitive() }
            if let error = voice.error { Text(error).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            HStack {
                Button(sidText("Отмена", "Cancel")) { voiceJob?.cancel(); voice.cancel() }
                Spacer()
                if voice.listening { Button(sidText("Остановить", "Stop")) { voice.stop() } }
                else if !voice.transcript.isEmpty { Button(sidText("Вставить", "Insert")) { draft = voice.transcript; voice.cancel() }.fontWeight(.semibold) }
            }
        }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
    }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.placeholder = pending == nil ? sidText("Напиши или скажи…", "Type or speak…") : sidText("Введи пароль…", "Enter password…")
        c.accent = WalletTheme.accent
        c.showModel = false; c.showMicrophone = true; c.builtInRecording = false; c.showCamera = pending == nil; c.builtInCamera = true; c.includeVideos = true
        c.showPhotos = pending == nil; c.showFiles = pending == nil; c.showPlugins = false
        c.useLiquidGlass = true; c.privateInput = true
        c.clearOnSend = false
        c.importLimits = ComposerImportLimits(maxCount: 1, maxItemBytes: 10 * 1024 * 1024, maxTotalBytes: 10 * 1024 * 1024)
        return c
    }
    private var composer: some View {
        NativeComposer(text: $draft, attachments: $attachments, model: $model,
                       focused: $focused, models: ["Local"], configuration: config, isGenerating: processing,
                       onSend: { submission in submit(submission) }, onVoice: {
                           guard store.unlocked, phase == .active, !voice.listening, !voice.pending else { return }
                           focused = false; voiceJob?.cancel(); voiceJob = Task { await voice.start(locale: locale) }
                       }, onStop: { captureJob?.cancel(); captureJob = nil; processing = false }, canSubmit: { submission in
                           store.unlocked && !processing && proposedRecord == nil && !voice.listening && !voice.pending && (!PassChatCapture.trim(submission.text).isEmpty || !submission.attachments.isEmpty)
                       })
    }
    private func add(_ request: String, _ reply: String, ids: [UUID] = []) {
        turns.append(Turn(request: request, reply: reply, records: ids))
        if turns.count > 50 { turns.removeFirst(turns.count - 50) }
    }
    private func consumed() { draft = ""; attachments = []; focused = false; voice.cancel() }
    private func submit(_ submission: ComposerSubmission) {
        guard store.unlocked, phase == .active, !processing, proposedRecord == nil else { return }
        let text = submission.text
        if let file = submission.attachments.first {
            guard pending == nil, submission.attachments.count == 1, file.data.count <= 10 * 1024 * 1024 else {
                add(sidText("Вложение", "Attachment"), sidText("Один файл до 10 МБ. Данные не сохранены.", "One file up to 10 MB. Nothing saved.")); return
            }
            processMedia(file, caption: text); return
        }
        if var account = pending {
            guard !PassChatCapture.trim(text).isEmpty, text.count <= 16_384 else { add("••••••••", sidText("Пароль не сохранён. Проверь длину.", "Password not saved. Check its length.")); return }
            account.password = text
            saveAccount(account, project: pendingProject); return
        }
        if PassIntelligencePolicy.isRetrieval(text) {
            let ids = PassNeuralSearch.results(store.records, query: text).prefix(20).map(\.id)
            add(sidText("Поиск в сейфе", "Search vault"), ids.isEmpty ? sidText("Ничего не найдено. Уточни название или проект.", "Nothing found. Try a title or project.") : sidText("Нашёл подходящие записи.", "Found matching items."), ids: ids)
            consumed(); return
        }
        switch PassChatCapture.parse(text) {
        case .account(let account): saveAccount(account, project: PassIntelligencePolicy.projectHint(text))
        case .missingPassword(let account):
            pending = account; pendingProject = PassIntelligencePolicy.projectHint(text); consumed()
            add(account.title, sidText("Отправь пароль следующим сообщением. Логин необязателен.", "Send the password in your next message. A username is optional."))
        case .secret(let title, let value):
            var record = SpyderIDRecord(kind: .notes); record.title = title; record.note = value; record.privateNote = true
            if title.hasSuffix("API key") { record.categoryLabel = "API key" }; record.searchDescription = PassIntelligencePolicy.projectHint(text)
            save(record)
        case .note(_, let value): processNote(value, forceSave: true)
        case .restricted:
            restrictedPrompt = true
            add(sidText("Защищённый ключ", "Protected key"), sidText("Seed-фразы и приватные ключи вводятся только в отдельном защищённом редакторе. Ничего не сохранено.", "Recovery phrases and private keys require the protected editor. Nothing saved.")); consumed()
        case .needsDescription:
            // Any otherwise unclassified text can be kept without a form. Never put raw text in a title.
            processNote(text)
        }
    }
    private func processNote(_ text: String, forceSave: Bool = false) {
        guard !PassChatCapture.trim(text).isEmpty, text.count <= 200000 else { return }
        processing = true; let session = store.passSession
        captureJob = Task { @MainActor in
            defer { if store.passSession == session { processing = false; captureJob = nil } }
            let plan: PassLocalPlanner.Plan?
            if PassIntelligencePolicy.containsSecretHint(text) { plan = nil }
            else { plan = await PassLocalPlanner.plan(text, media: false) }
            guard !Task.isCancelled, store.unlocked, store.passSession == session, phase == .active else { return }
            if !forceSave && plan?.action == "search" {
                let ids = PassNeuralSearch.results(store.records, query: text).prefix(20).map(\.id)
                add(sidText("Поиск в сейфе", "Search vault"), ids.isEmpty ? sidText("Ничего не найдено.", "Nothing found.") : sidText("Нашёл подходящие записи.", "Found matching items."), ids: ids); consumed(); return
            }
            var record = SpyderIDRecord(kind: .notes)
            record.title = sidText("Личная заметка", "Personal note"); record.note = text; record.privateNote = true
            record.categoryLabel = plan?.category ?? "Note"
            record.searchDescription = PassIntelligencePolicy.projectHint(text)
            save(record)
        }
    }
    private func processMedia(_ file: ComposerAttachment, caption: String) {
        processing = true; focused = false
        let session = store.passSession
        captureJob = Task { @MainActor in
            defer { if store.passSession == session { processing = false; captureJob = nil } }
            do {
                let result = try await PassMediaIntelligence.inspect(data: file.data, name: file.name, locale: locale)
                guard !Task.isCancelled, store.unlocked, store.passSession == session, phase == .active else { return }
                if let credential = PassIntelligencePolicy.credential(caption: caption, evidence: result.text) {
                    var record = SpyderIDRecord(kind: .passwords)
                    record.title = credential.service; record.website = credential.host; record.username = credential.username; record.password = credential.secret
                    record.categoryLabel = "Account"; record.fileData = file.data; record.fileName = result.name
                    record.searchDescription = PassIntelligencePolicy.projectHint(caption)
                    proposedRecord = record; proposedOCR = true; proposedReplacement = matchingAccount(record); proposalPartial = result.partial
                    return
                }
                if let secret = PassIntelligencePolicy.key(caption: caption, evidence: result.text) {
                    var record = SpyderIDRecord(kind: .notes)
                    record.title = secret.title; record.note = secret.value; record.privateNote = true; record.categoryLabel = "API key"
                    record.fileData = file.data; record.fileName = result.name; record.searchDescription = PassIntelligencePolicy.projectHint(caption)
                    proposedRecord = record; proposedOCR = true; proposalPartial = result.partial; return
                }
                var record = SpyderIDRecord(kind: .documents)
                var category = PassIntelligencePolicy.category(caption: caption, evidence: result.text, media: result.kind)
                if category == result.kind, !PassIntelligencePolicy.containsSecretHint(caption + " " + result.text) {
                    let plan = await PassLocalPlanner.plan(caption + "\n" + result.text + "\n" + result.labels.joined(separator: ", "), media: true)
                    guard !Task.isCancelled, store.unlocked, store.passSession == session, phase == .active else { return }
                    if let plan, plan.action == "save" { category = plan.category }
                }
                record.categoryLabel = category
                record.title = category == "Media" ? sidText("Изображение", "Image") : category
                record.fileName = result.name; record.fileData = file.data
                // Keep the user's caption encrypted in the record. Do not place possible passwords in searchable metadata.
                record.note = String(caption.prefix(200000)); record.privateNote = true
                record.searchDescription = PassIntelligencePolicy.projectHint(caption)
                if !PassIntelligencePolicy.containsSecretHint(caption + " " + result.text), !PassIntelligencePolicy.restricted(caption + " " + result.text) {
                    record.recognizedText = String(result.text.prefix(20000))
                    let metadata = [record.searchDescription, PassIntelligencePolicy.metadataCaption(caption)].compactMap { $0 } + result.labels
                    if !metadata.isEmpty { record.searchDescription = String(metadata.joined(separator: ", ").prefix(2000)) }
                }
                save(record, partial: result.partial)
            } catch {
                guard !Task.isCancelled, store.unlocked, store.passSession == session else { return }
                add(sidText("Вложение", "Attachment"), sidText("Не удалось обработать файл. Оригинал остался в поле ввода.", "Could not process the file. The original remains in the composer."))
            }
        }
    }
    private func matchingAccount(_ record: SpyderIDRecord) -> SpyderIDRecord? {
        guard !record.website.isEmpty, !record.username.isEmpty else { return nil }
        let matches = store.records.filter { $0.kind == .passwords && $0.passkey == nil && $0.website == record.website && $0.username == record.username }
        return matches.count == 1 ? matches.first : nil
    }
    private func saveAccount(_ account: PassChatCapture.Account, project: String? = nil) {
        var record = SpyderIDRecord(kind: .passwords)
        record.title = account.title; record.website = account.website; record.username = account.username; record.password = account.password
        record.categoryLabel = "Account"; record.searchDescription = project
        if let old = matchingAccount(record) {
            if old.password == record.password {
                pending = nil; consumed(); add(sidText("Аккаунт", "Account"), sidText("Эта запись уже сохранена.", "This item is already saved."), ids: [old.id]); return
            }
            proposedRecord = record; proposedReplacement = old; proposedOCR = false; return
        }
        save(record)
    }
    private func save(_ record: SpyderIDRecord, replacingExisting: Bool = false, partial: Bool = false) {
        do {
            if replacingExisting { try store.save(record, replacingExisting: true) } else { try store.save(record) }
            pending = nil; pendingProject = nil; clearProposal(); consumed()
            let reply = partial ? sidText("Оригинал сохранён. Выполнен частичный анализ файла.", "Original saved. File analysis was partial.") : sidText("Сохранено в Spider Pass.", "Saved in Spider Pass.")
            add(sidText("Сохранить защищённую запись", "Save protected item"), reply, ids: [record.id])
            suggestPublicCategory(record)
        } catch {
            add(sidText("Сохранение", "Save"), sidText("Не удалось сохранить запись. Введённые данные ещё в поле. Проверь и повтори.", "Could not save. Your input is still in the composer. Check and retry."))
        }
    }
    private func suggestPublicCategory(_ record: SpyderIDRecord) {
        // Only a fixed public service enum can cross the network; never the record or chat.
        guard record.kind == .passwords, let service = PassGeminiService(host: record.website), PassGeminiClient.enabled else { return }
        let session = store.passSession
        geminiJob?.cancel()
        geminiJob = Task { @MainActor in
            let suggestion = await PassGeminiClient.category(for: service)
            guard !Task.isCancelled, store.unlocked, store.passSession == session, phase == .active, let suggestion else { return }
            add("Gemini", sidText("Предложенная категория: ", "Suggested category: ") + suggestion)
        }
    }
    private func clearTransient() {
        voiceJob?.cancel(); voiceJob = nil; geminiJob?.cancel(); geminiJob = nil
        captureJob?.cancel(); captureJob = nil; processing = false; clearProposal()
        voice.cancel(); draft = ""; attachments = []; pending = nil; pendingProject = nil; focused = false
    }
    private func clear() { clearTransient(); turns = []; settings = false; modelSettings = false; showQuickCapture = false; protectedEntry = false; restrictedPrompt = false }
}

@MainActor private struct PassProtectedSecretEntry: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var title = "Recovery key"
    @State private var value = ""
    @State private var failed = false
    let save: (String, String) throws -> Void
    var body: some View {
        SIDPage {
            Text(sidText("Защищённый ключ", "Protected key")).font(.largeTitle.bold())
            NativePrivateField(sidText("Название (без секрета)", "Title (no secret)"), text: $title)
            SecureField(sidText("Секрет", "Secret"), text: $value).autocorrectionDisabled().textInputAutocapitalization(.never).padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 20))
            Button(sidText("Сохранить", "Save")) {
                guard store.unlocked, phase == .active else { return }
                do { try save(title, value); value = ""; dismiss() } catch { failed = true }
            }.buttonStyle(SpyderActionButtonStyle(.primary)).disabled(value.isEmpty || title.isEmpty || !store.unlocked)
            if failed { Text(sidText("Не удалось сохранить запись.", "Could not save the record.")).foregroundStyle(WalletTheme.secondary) }
        }.navigationTitle("Spider Pass").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Отмена", "Cancel")) { dismiss() } } }
        .onChange(of: phase) { _, value in if value == .background { self.value = ""; dismiss() } }
        .onChange(of: store.unlocked) { _, open in if !open { value = ""; dismiss() } }
        .onDisappear { value = "" }.privacySensitive().modifier(SIDPrivacyShield())
    }
}

/// The exact same composer and save pipeline in the quick modal, not a second editor.
struct PassQuickCaptureSheet: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SpyderVaultChatView(initialMode: .capture)
                .environmentObject(store)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { dismiss() } } }
                .navigationDestination(for: SIDVaultRoute.self) { route in
                    if case .record(let id) = route { SIDRecordView(id: id).environmentObject(store) }
                }
        }.onChange(of: store.unlocked) { _, open in if !open { dismiss() } }
    }
}
