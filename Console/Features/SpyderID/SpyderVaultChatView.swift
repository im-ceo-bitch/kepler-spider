import SwiftUI
import NativeComposerKit
import AVFoundation

/// Private search and capture. Only local metadata is interpreted; secrets use the record editor.
struct SpyderVaultChatView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.scenePhase) private var phase
    @StateObject private var voice = PassSpeech()
    @State private var draft = ""
    @State private var query = ""
    @State private var editor: SpyderIDRecord?
    @State private var attachments: [ComposerAttachment] = []
    @State private var model = 0
    @State private var focused = false
    @State private var locale = "ru-RU"
    @State private var mode: PassQuickMode
    @State private var message: String?
    @State private var voiceJob: Task<Void, Never>?
    init(initialMode: PassQuickMode = .search) { _mode = State(initialValue: initialMode) }
    private var results: [SpyderIDRecord] { query.isEmpty ? [] : PassSearch.results(store.records, query: query) }
    var body: some View {
        NativeComposerHost(focused: focused) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Image(systemName: "lock.bubble.fill").font(.largeTitle).foregroundStyle(WalletTheme.accentText)
                        Text(mode == .search ? sidText("Найди нужное.", "Find what matters.") : sidText("Сохрани за секунды.", "Save in seconds.")).font(.largeTitle.weight(.semibold))
                        Label(sidText("На устройстве · без AI-сервера", "On device · no AI server"), systemImage: "wifi.slash").font(.footnote)
                    }.padding(24).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(WalletTheme.onInk).background(WalletTheme.ink, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                    Picker(sidText("Действие", "Action"), selection: $mode) {
                        Text(sidText("Найти", "Find")).tag(PassQuickMode.search)
                        Text(sidText("Сохранить", "Save")).tag(PassQuickMode.capture)
                    }.pickerStyle(.segmented)
                    Text(sidText("Говорите только название и назначение. Пароли, seed-фразы и ключи вводятся отдельно в защищённом поле.", "Speak only the title and purpose. Passwords, seed phrases and keys go into a separate secure field.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    if mode == .capture {
                        HStack {
                            Button { openEditor(.account) } label: { Label(sidText("Пароль", "Password"), systemImage: "key.horizontal").frame(minHeight: 44) }
                            Spacer()
                            Button { openEditor(.secret) } label: { Label(sidText("Секрет", "Secret"), systemImage: "lock").frame(minHeight: 44) }
                        }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                        HStack {
                            Button { openEditor(.document) } label: { Label("PDF / Photo", systemImage: "doc").frame(minHeight: 44) }
                            Spacer()
                            Button { openEditor(.note) } label: { Label(sidText("Заметка", "Note"), systemImage: "note.text").frame(minHeight: 44) }
                        }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                    }
                    Picker(sidText("Язык голоса", "Voice language"), selection: $locale) {
                        Text("Русский").tag("ru-RU"); Text("English").tag("en-US"); Text("O‘zbekcha").tag("uz-UZ")
                    }.font(.subheadline).disabled(voice.listening || voice.pending)
                    if voice.listening || voice.pending || !voice.transcript.isEmpty || voice.error != nil {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(voice.listening ? sidText("Слушаю локально…", "Listening on device…") : sidText("Голосовой ввод", "Voice input"), systemImage: "waveform")
                                .font(.headline)
                            if voice.pending { ProgressView() }
                            if !voice.transcript.isEmpty { Text(voice.transcript).font(.body).textSelection(.disabled) }
                            if let error = voice.error { Text(error).font(.footnote).foregroundStyle(WalletTheme.secondary) }
                            HStack {
                                Button(sidText("Отмена", "Cancel")) { voiceJob?.cancel(); voice.cancel() }
                                Spacer()
                                if voice.listening { Button(sidText("Остановить", "Stop")) { voice.stop() } }
                                else if !voice.transcript.isEmpty { Button(sidText("Использовать", "Use")) { draft = voice.transcript; voice.cancel() }.fontWeight(.semibold) }
                            }
                        }.padding(18).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(WalletTheme.secondary) }
                    if mode == .search && !query.isEmpty {
                        Text(sidText("Результаты", "Results")).font(.title3.weight(.semibold))
                        if results.isEmpty { ContentUnavailableView(sidText("Нет совпадений", "No matches"), systemImage: "magnifyingglass", description: Text(sidText("Попробуйте название, проект или категорию.", "Try a title, project or category."))) }
                        ForEach(results) { item in
                            NavigationLink(value: SIDVaultRoute.record(item.id)) {
                                HStack(spacing: 14) {
                                    Image(systemName: item.kind.symbol).font(.title2).foregroundStyle(WalletTheme.accentText)
                                    VStack(alignment: .leading, spacing: 4) { Text(item.title).font(.headline); Text(item.categoryLabel ?? item.kind.title).font(.caption).foregroundStyle(WalletTheme.secondary) }
                                    Spacer(); Image(systemName: "lock").foregroundStyle(WalletTheme.secondary)
                                }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }.background(WalletTheme.canvas)
        } composer: { composer } bottomBar: { EmptyView() }
        .navigationTitle("Pass Intelligence").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { SIDEditView(initial: $0).environmentObject(store).spyderNativeSheetChrome() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onChange(of: store.unlocked) { _, open in if !open { clear() } }
        .onChange(of: mode) { _, _ in clear() }
        .onDisappear { clear() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in voiceJob?.cancel(); voice.cancel() }
    }
    private var config: ComposerConfiguration {
        var c = ComposerConfiguration()
        c.placeholder = mode == .search ? sidText("Найти по описанию…", "Find by description…") : sidText("Название и назначение…", "Title and purpose…")
        c.accent = WalletTheme.accent
        c.showModel = false; c.showMicrophone = true; c.builtInRecording = false; c.showCamera = false
        c.showPhotos = false; c.showFiles = false; c.showPlugins = false
        c.useLiquidGlass = false; c.privateInput = true
        return c
    }
    private var composer: some View {
        NativeComposer(text: $draft, attachments: $attachments, model: $model,
                       focused: $focused, models: ["Local"], configuration: config,
                       onSend: { submission in
                           guard store.unlocked, phase == .active else { return }
                           let text = String(submission.text.prefix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
                           message = nil
                           if mode == .search { query = text }
                           else if let plan = PassLanguage.capture(text) { openEditor(plan.kind, plan: plan) }
                           else { message = sidText("Для секретных фраз используйте отдельное защищённое поле.", "Use the separate secure field for secret phrases.") }
                       }, onVoice: {
                           guard store.unlocked, phase == .active, !voice.listening, !voice.pending else { return }
                           focused = false; voiceJob?.cancel(); voiceJob = Task { await voice.start(locale: locale) }
                       }, canSubmit: { submission in
                           store.unlocked && !voice.listening && !voice.pending && !submission.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && submission.attachments.isEmpty
                       })
    }
    private func openEditor(_ kind: PassLanguage.CaptureKind, plan: PassLanguage.Capture? = nil) {
        guard store.unlocked else { return }
        voiceJob?.cancel(); voice.cancel(); focused = false
        var item = SpyderIDRecord(kind: kind == .account ? .passwords : (kind == .document ? .documents : .notes))
        item.title = plan?.title ?? ""; item.categoryLabel = plan?.category
        if kind == .note { item.privateNote = false }
        if kind == .secret { item.privateNote = true; item.categoryLabel = plan?.category ?? "Secret" }
        editor = item
    }
    private func clear() { voiceJob?.cancel(); voiceJob = nil; voice.cancel(); draft = ""; query = ""; editor = nil; attachments = []; focused = false; message = nil }
}
