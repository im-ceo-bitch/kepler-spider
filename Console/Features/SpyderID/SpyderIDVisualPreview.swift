import SwiftUI
import UIKit
import UniformTypeIdentifiers
import PDFKit
import AuthenticationServices

// Kept source-compatible with the stage-one WalletHomeView entry point.
struct SpyderIDPreviewEntry: View {
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Spyder Vault").font(.title2.weight(.semibold))
                    Spacer()
                    Image(systemName: "lock").accessibilityHidden(true)
                }
                Text(sidText("Пароли, документы и заметки", "Passwords, documents and notes")).font(.subheadline)
                HStack {
                    Text(sidText("Открыть сейф", "Open vault"))
                    Spacer()
                    Image(systemName: "arrow.up.right").accessibilityHidden(true)
                }.font(.footnote.weight(.medium))
            }
            .padding(20).foregroundStyle(WalletTheme.onInk)
            .background(WalletTheme.ink, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
        }.buttonStyle(.plain)
    }
}

struct SIDPrivacyShield: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    func body(content: Content) -> some View {
        content
            .accessibilityHidden(scenePhase != .active)
            .overlay {
                if scenePhase != .active {
                    WalletTheme.canvas.ignoresSafeArea()
                        .overlay(Image(systemName: "lock.fill").font(.largeTitle))
                }
            }
    }
}

private struct SIDPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24, content: content)
                .padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
    }
}

enum SIDVaultRoute: Hashable {
    case catalog(SpyderIDKind?), passkeys, record(UUID), chat
}

struct SpyderIDVisualPreview: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = SpyderIDStore()
    let openChat: Bool
    let tabRoot: Bool
    init(openChat: Bool = false, tabRoot: Bool = false) { self.openChat = openChat; self.tabRoot = tabRoot }
    @State private var chatOpened = false
    @State private var unlockJob: Task<Void, Never>?
    @State private var query = ""
    @State private var path: [SIDVaultRoute] = []
    @State private var editor: SpyderIDRecord?
    @State private var settings = false
    private var matches: [SpyderIDRecord] { SIDVaultCatalog.match(store.records, category: nil, query: query) }
    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        NavigationStack(path: $path) {
            SIDPage {
                if store.unlocked {
                    vault
                } else { locked }
            }
                .navigationTitle(tabRoot ? "Vault" : "Private Vault").navigationBarTitleDisplayMode(.inline)
                .navigationDestination(for: SIDVaultRoute.self) { route in
                    switch route {
                    case .catalog(let kind): SIDCatalogPage(category: kind).environmentObject(store)
                    case .passkeys: SIDCatalogPage(category: nil, passkeysOnly: true).environmentObject(store)
                    case .record(let id): SIDRecordView(id: id).environmentObject(store)
                    case .chat: SpyderVaultChatView().environmentObject(store)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if !tabRoot { Button(sidText("Закрыть", "Close")) { reset(); dismiss() } }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 4) {
                            Button { reset() } label: { Image(systemName: "lock").frame(minWidth: 44, minHeight: 44) }
                                .accessibilityLabel(sidText("Заблокировать сейф", "Lock vault"))
                            Menu {
                                ForEach(SpyderIDKind.allCases) { kind in Button(kind.title) { if store.unlocked { editor = SpyderIDRecord(kind: kind) } } }
                            } label: { Image(systemName: "plus").foregroundStyle(WalletTheme.accentText).frame(minWidth: 44, minHeight: 44) }
                                .accessibilityLabel(sidText("Добавить запись", "Add item"))
                        }
                        .disabled(!store.unlocked).opacity(store.unlocked ? 1 : 0)
                        .accessibilityHidden(!store.unlocked)
                    }
                }
        }
        .tint(WalletTheme.ink)
        .privacySensitive().modifier(SIDPrivacyShield())
        .sheet(item: $editor) { value in SIDEditView(initial: value).environmentObject(store).environmentObject(wallet).spyderNativeSheetChrome() }
        .sheet(isPresented: $settings) { SIDSettingsView().environmentObject(store).environmentObject(wallet).spyderNativeSheetChrome() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { reset() }
            else if phase == .active { store.reload() }
        }
        .onChange(of: store.unlocked) { _, unlocked in
            if !unlocked { path = []; editor = nil; settings = false; query = ""; chatOpened = false }
            else if openChat && !chatOpened { chatOpened = true; path = [.chat] }
        }
        .onDisappear { unlockJob?.cancel(); unlockJob = nil; store.lock() }
        .onChange(of: wallet.unlocked) { _, open in if !open { reset() } }
    }
    private func reset() { unlockJob?.cancel(); unlockJob = nil; editor = nil; settings = false; path = []; query = ""; chatOpened = false; store.lock() }
    private var locked: some View {
        Group {
            VStack(spacing: 20) {
                Image(systemName: "faceid").font(.system(size: 56)).accessibilityHidden(true)
                Text(sidText("Личный сейф", "Your personal vault")).font(.largeTitle.weight(.semibold))
                Text(sidText("Face ID или код-пароль устройства", "Face ID or device passcode"))
                    .foregroundStyle(WalletTheme.secondary)
                Button {
                    let accounts = wallet.accounts.map(\.id)
                    unlockJob?.cancel()
                    unlockJob = Task { await store.unlock(accounts: accounts) }
                } label: {
                    if store.busy { ProgressView().tint(WalletTheme.contrast) }
                    else { Text(sidText("Открыть сейф", "Unlock vault")) }
                }.buttonStyle(SpyderActionButtonStyle()).disabled(store.busy)
                if let error = store.error { Text(error).foregroundStyle(.red).font(.footnote) }
            }.multilineTextAlignment(.center).padding(.vertical, 24)
            Label(sidText("Сейф принадлежит вашему Spyder ID. Для восстановления на другом устройстве сохраните зашифрованную копию.", "Your vault belongs to your Spyder ID. Save an encrypted backup to recover on another device."), systemImage: "iphone")
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }
    }
    private var vault: some View {
        Group {
            SpyderVaultSearchField(query: $query, prompt: sidText("Поиск в хранилище", "Search vault"),
                    clearAccessibilityLabel: sidText("Очистить поиск", "Clear search"))
            Label(store.binding == nil ? sidText("Старый локальный сейф · без Spyder ID", "Legacy local vault · no Spyder ID") : sidText("Зашифрованный Vault вашего Spyder ID", "Encrypted vault of your Spyder ID"), systemImage: "checkmark.shield")
                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            if !searching {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 12) {
                    ForEach(SpyderIDKind.allCases) { kind in
                        NavigationLink(value: SIDVaultRoute.catalog(kind)) {
                            categoryTile(kind.title, symbol: kind.symbol, count: store.records.filter { $0.kind == kind && $0.passkey == nil }.count)
                        }.buttonStyle(.plain)
                    }
                    NavigationLink(value: SIDVaultRoute.passkeys) {
                        categoryTile("Passkeys", symbol: "person.badge.key.fill", count: store.records.filter { $0.passkey != nil }.count)
                    }.buttonStyle(.plain)
                    NavigationLink(value: SIDVaultRoute.catalog(nil)) {
                        categoryTile(sidText("Все записи", "All items"), symbol: "square.grid.2x2", count: store.records.count)
                    }.buttonStyle(.plain)
                }
            }
            NavigationLink(value: SIDVaultRoute.chat) {
                HStack(spacing: 14) {
                    Image(systemName: "lock.bubble.fill").font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Vault Chat").font(.headline)
                        Text(sidText("Поиск и сохранение данных", "Search and save data")).font(.caption)
                    }
                    Spacer(); Image(systemName: "chevron.right").font(.caption)
                }.foregroundStyle(WalletTheme.onInk).padding(18)
                    .background(WalletTheme.ink, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
            }.buttonStyle(.plain)
            HStack {
                Text(!searching ? sidText("Недавние", "Recent") : sidText("Результаты", "Results")).font(.title3.weight(.semibold))
                Spacer()
                NavigationLink(value: SIDVaultRoute.catalog(nil)) { Text(sidText("Все", "All")).font(.subheadline).foregroundStyle(WalletTheme.accentText) }
            }
            SIDRecordList(items: searching ? matches : Array(matches.prefix(5)))
            if let error = store.error { Text(error).font(.footnote).foregroundStyle(.red) }
            Divider()
            Button { settings = true } label: {
                HStack { Label(sidText("Резервные копии и настройки", "Backups and settings"), systemImage: "externaldrive"); Spacer(); Image(systemName: "chevron.right").font(.caption) }.frame(minHeight: 44)
            }.buttonStyle(.plain)
        }
    }
    private func categoryTile(_ title: String, symbol: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: symbol).font(.title2).foregroundStyle(WalletTheme.accentText)
                Spacer(); Text(String(count)).font(.title3.weight(.semibold)).monospacedDigit()
            }
            Text(title).font(.headline)
        }.padding(16).frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .modifier(SpyderCardSurface())
            .accessibilityElement(children: .combine)
    }
}

private struct SIDVaultCatalog {
    static func match(_ records: [SpyderIDRecord], category: SpyderIDKind?, query: String, passkeysOnly: Bool = false) -> [SpyderIDRecord] {
        return records.filter {
            let typeMatches = passkeysOnly ? $0.passkey != nil : (category == nil || ($0.kind == category && $0.passkey == nil))
            return typeMatches && SpyderVaultSearch.matches(query, fields: [$0.title, $0.website, $0.username, $0.fileName ?? "", $0.categoryLabel ?? "", $0.note, $0.passkey?.relyingParty ?? ""])
        }
            .sorted { $0.modified > $1.modified }
    }
}

private struct SIDCatalogPage: View {
    @EnvironmentObject private var store: SpyderIDStore
    let category: SpyderIDKind?
    var passkeysOnly = false
    @State private var query = ""
    @State private var editor: SpyderIDRecord?
    var body: some View {
        SIDPage {
            if store.unlocked {
                SpyderVaultSearchField(query: $query, prompt: sidText("Поиск в хранилище", "Search vault"),
                    clearAccessibilityLabel: sidText("Очистить поиск", "Clear search"))
                if passkeysOnly {
                    Label(sidText("Существующие ключи. Создание через системное расширение пока недоступно.", "Existing keys. Creation through the system extension is currently unavailable."), systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                SIDRecordList(items: SIDVaultCatalog.match(store.records, category: category, query: query, passkeysOnly: passkeysOnly),
                              emptyDescription: passkeysOnly ? sidText("Нет сохранённых ключей, соответствующих поиску.", "No saved keys match this search.") : sidText("Добавьте запись или измените поиск.", "Add an item or change your search."))
            }
        }.navigationTitle(passkeysOnly ? "Passkeys" : category?.title ?? sidText("Все записи", "All items"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.unlocked && !passkeysOnly {
                        Menu {
                            ForEach(category.map { [$0] } ?? SpyderIDKind.allCases) { kind in Button(kind.title) { editor = SpyderIDRecord(kind: kind) } }
                        } label: { Image(systemName: "plus").foregroundStyle(WalletTheme.ink).frame(minWidth: 44, minHeight: 44) }.accessibilityLabel(sidText("Добавить запись", "Add item"))
                    }
                }
            }
            .sheet(item: $editor) { SIDEditView(initial: $0).environmentObject(store).spyderNativeSheetChrome() }
            .onChange(of: store.unlocked) { _, open in if !open { query = ""; editor = nil } }
            .privacySensitive().modifier(SIDPrivacyShield())
    }
}

private struct SIDRecordList: View {
    let items: [SpyderIDRecord]
    var emptyDescription = sidText("Добавьте запись или измените поиск.", "Add an item or change your search.")
    var body: some View {
        if items.isEmpty {
            ContentUnavailableView(sidText("Нет записей", "No items"), systemImage: "lock", description: Text(emptyDescription))
        } else {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    NavigationLink(value: SIDVaultRoute.record(item.id)) {
                        HStack(spacing: 12) {
                            Image(systemName: item.passkey == nil ? item.kind.symbol : "person.badge.key.fill").frame(width: 44, height: 44)
                                .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title + (item.isDraft == true ? " · Draft" : "")).font(.headline)
                                Text(item.kind == .passwords ? item.username : (item.fileName ?? item.kind.title)).font(.caption).foregroundStyle(WalletTheme.secondary)
                            }
                            Spacer(minLength: 4); Image(systemName: "chevron.right").font(.caption).foregroundStyle(WalletTheme.secondary)
                        }.padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }
}

struct SIDEditView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @State private var value: SpyderIDRecord
    @State private var importer = false
    @State private var error: String?
    @State private var assistantDescription = ""
    @State private var proposedTitle: String?
    @State private var proposedCategory: String?
    @State private var consent = false
    @State private var processing = false
    @AppStorage("spyder.id.gemini.model") private var model = "gemini-3.5-flash"
    private let replacingExisting: Bool
    init(initial: SpyderIDRecord, replacingExisting: Bool = false) { _value = State(initialValue: initial); self.replacingExisting = replacingExisting }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(sidText("Название", "Title"), text: $value.title)
                    if let passkey = value.passkey {
                        Label("Passkey", systemImage: "person.badge.key.fill")
                        Text(passkey.relyingParty)
                        Text(value.username)
                        Text(sidText("Ключ и привязку к сайту нельзя изменять вручную.", "The key and website binding cannot be edited manually.")).font(.footnote)
                    } else if value.kind == .passwords {
                        TextField(sidText("Сайт", "Website"), text: $value.website)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField(sidText("Логин", "Username"), text: $value.username)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField(sidText("Пароль", "Password"), text: $value.password).textContentType(.newPassword)
                        Button(sidText("Создать надёжный пароль", "Generate a strong password")) {
                            do { value.password = try SpyderIDCodec.password() } catch { self.error = error.localizedDescription }
                        }
                    } else if value.kind == .documents {
                        if let name = value.fileName { Label(name, systemImage: "doc") }
                        TextField(sidText("Категория", "Category"), text: Binding(get: { value.categoryLabel ?? "" }, set: { value.categoryLabel = $0 }))
                        Button(sidText("Выбрать PDF или изображение", "Choose PDF or image")) { importer = true }
                        Text(sidText("Не больше 10 МБ. Файл будет зашифрован внутри сейфа.", "Up to 10 MB. The file will be encrypted inside the vault."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                Section(sidText("Заметка", "Note")) {
                    TextEditor(text: $value.note).frame(minHeight: 120)
                        .autocorrectionDisabled().accessibilityLabel(sidText("Текст заметки", "Note text"))
                }
                if value.kind == .documents {
                    Section(sidText("Помощник", "Assistant")) {
                        Button(sidText("Распознать текст на устройстве", "Recognize text on device")) {
                            guard let data = value.fileData else { return }; processing = true
                            Task { @MainActor in
                                defer { processing = false }
                                do {
                                    let text = try await SIDAssistant.extract(data)
                                    guard store.unlocked else { return }
                                    if text.isEmpty { error = sidText("Текст не найден. Документ можно сохранить без распознавания.", "No text found. You can save the document without recognition.") }
                                    else { value.note = String((value.note + "\n" + text).prefix(200000)) }
                                } catch { self.error = error.localizedDescription }
                            }
                        }.disabled(processing || value.fileData == nil)
                        TextField(sidText("Описание для Gemini, без личных данных", "Description for Gemini, no personal data"), text: $assistantDescription, axis: .vertical)
                        Button(sidText("Предложить название через Gemini", "Suggest a title with Gemini")) { consent = true }
                            .disabled(processing || assistantDescription.isEmpty)
                        if processing { ProgressView() }
                        if let title = proposedTitle, let category = proposedCategory {
                            Text(title).font(.headline); Text(category)
                            Button(sidText("Применить предложение", "Apply suggestion")) { value.title = title; value.categoryLabel = category; proposedTitle = nil; proposedCategory = nil }
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Button(sidText("Сохранить", "Save")) {
                        do { try store.save(value, replacingExisting: replacingExisting); dismiss() } catch { self.error = error.localizedDescription }
                    }.disabled(!store.unlocked)
                }
            }
            .navigationTitle(value.kind.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Отмена", "Cancel")) { dismiss() } } }
        }.tint(WalletTheme.ink).privacySensitive().modifier(SIDPrivacyShield())
        .confirmationDialog(sidText("Отправить только введённое описание в Google Gemini?", "Send only the entered description to Google Gemini?"), isPresented: $consent, titleVisibility: .visible) {
            Button(sidText("Отправить описание", "Send description")) {
                processing = true; error = nil
                Task { @MainActor in
                    defer { processing = false }
                    do {
                        let suggestion = try await SIDAssistant.suggest(description: assistantDescription, model: model)
                        guard store.unlocked else { return }
                        proposedTitle = suggestion.title; proposedCategory = suggestion.category
                    } catch { self.error = sidText("Gemini недоступен. Проверьте API-ключ, модель и сеть. Документ не изменён.", "Gemini is unavailable. Check the API key, model and network. Document was not changed.") }
                }
            }
            Button(sidText("Отмена", "Cancel"), role: .cancel) {}
        } message: { Text(assistantDescription) }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.pdf, .image]) { result in
            guard store.unlocked else { return }
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 10 * 1024 * 1024 else { throw SpyderIDFailure.tooLarge }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 10 * 1024 * 1024 + 1) ?? Data()
                guard data.count <= 10 * 1024 * 1024 else { throw SpyderIDFailure.tooLarge }
                guard PDFDocument(data: data) != nil || UIImage(data: data) != nil else { throw SpyderIDFailure.invalidRecord }
                value.fileData = data; value.fileName = url.lastPathComponent
                if value.title.isEmpty { value.title = url.deletingPathExtension().lastPathComponent }
                error = nil
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: store.unlocked) { _, unlocked in if !unlocked { value = SpyderIDRecord(kind: value.kind); assistantDescription = ""; proposedTitle = nil; proposedCategory = nil; dismiss() } }
    }
}

private struct SIDRecordView: View {
    let id: UUID
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    @State private var reveal = false
    @State private var authorizing = false
    @State private var accessTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var phase
    @State private var editing: SpyderIDRecord?
    @State private var deleting = false
    @State private var message: String?
    @State private var exportDocument: SIDTransferDocument?
    @State private var exporting = false
    private var record: SpyderIDRecord? { store.records.first { $0.id == id } }
    var body: some View {
        SIDPage {
            if let record {
                VStack(spacing: 10) {
                    Image(systemName: record.kind.symbol).font(.largeTitle).foregroundStyle(WalletTheme.accentText)
                        .frame(width: 64, height: 64).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
                    Text(record.title).font(.title.weight(.semibold))
                    Text(record.kind.title).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }.frame(maxWidth: .infinity)
                if let passkey = record.passkey {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 18) {
                            Label("Passkey", systemImage: "person.badge.key.fill")
                            detail(sidText("Сайт", "Website"), passkey.relyingParty)
                            detail(sidText("Аккаунт", "Account"), record.username)
                            Text(sidText("Ключ сохранён. Системное расширение входа пока недоступно.", "Key is stored. The system sign-in extension is not currently available."))
                            Text(passkey.backedUp ? sidText("Ключ включён в экспортированную или восстановленную копию.", "This key was exported or restored in an encrypted backup.") : sidText("Создайте зашифрованную резервную копию, чтобы не потерять доступ при смене телефона.", "Create an encrypted backup to preserve access when changing phones."))
                                .font(.footnote).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                } else if record.kind == .passwords {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 18) {
                            detail(sidText("Сайт", "Website"), record.website)
                            Divider()
                            detail(sidText("Логин", "Username"), record.username)
                            Divider()
                            HStack {
                                detail(sidText("Пароль", "Password"), reveal ? record.password : "••••••••••••")
                                Spacer()
                                Button { if reveal { reveal = false } else { authorize(.reveal) } } label: {
                                    Image(systemName: reveal ? "eye.slash" : "eye").frame(minWidth: 44, minHeight: 44)
                                }.accessibilityLabel(sidText("Показать или скрыть пароль", "Show or hide password")).disabled(authorizing)
                            }
                        }
                    }
                    Button(sidText("Копировать пароль", "Copy password")) { authorize(.copy) }
                        .buttonStyle(SpyderActionButtonStyle()).disabled(authorizing)
                    Button(sidText("Копировать логин", "Copy username")) { copy(record.username) }
                        .buttonStyle(SpyderActionButtonStyle(.secondary))
                }
                if record.isDraft == true {
                    Text(sidText("Этот пароль создан в Safari. Убедитесь, что регистрация завершена, затем подтвердите сохранение.", "This password was created in Safari. Check that registration completed, then confirm saving."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Подтвердить сохранение", "Confirm saving")) {
                        var confirmed = record; confirmed.isDraft = false
                        do { try store.save(confirmed, replacingExisting: true) } catch { message = error.localizedDescription }
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                }
                if let data = record.fileData {
                    if PDFDocument(data: data) != nil {
                        SIDPDFView(data: data).frame(height: 420).clipShape(RoundedRectangle(cornerRadius: 16))
                    } else if let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(record.title)
                    }
                    Text(record.fileName ?? "").font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Экспортировать документ", "Export document")) {
                        exportDocument = SIDTransferDocument(data: data); exporting = true
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    Text(sidText("Экспортируемая копия не зашифрована сейфом. Вы сами выбираете место сохранения.", "The exported copy is not vault-encrypted. You choose its destination."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                if !record.note.isEmpty { WalletCard { Text(record.note).frame(maxWidth: .infinity, alignment: .leading) } }
                if let message { Text(message).font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
                Button(sidText("Изменить", "Edit")) { if record.kind == .passwords { authorize(.edit) } else { editing = record } }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(authorizing)
                Button(sidText("Удалить запись", "Delete item"), role: .destructive) { deleting = true }
                    .frame(minHeight: 44)
            } else {
                ContentUnavailableView(sidText("Запись недоступна", "Item unavailable"), systemImage: "lock", description: Text(sidText("Запись удалена или сейф заблокирован.", "The item was deleted or the vault is locked.")))
            }
        }.navigationTitle(sidText("Запись", "Item")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive().modifier(SIDPrivacyShield())
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .data, defaultFilename: record?.fileName ?? "document") { result in
            exportDocument = nil
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .sheet(item: $editing) { SIDEditView(initial: $0, replacingExisting: true).environmentObject(store).spyderNativeSheetChrome() }
        .confirmationDialog(sidText("Удалить без возможности восстановления?", "Delete permanently?"), isPresented: $deleting, titleVisibility: .visible) {
            Button(sidText("Удалить", "Delete"), role: .destructive) {
                do { try store.delete(id); dismiss() } catch { message = error.localizedDescription }
            }
            Button(sidText("Отмена", "Cancel"), role: .cancel) {}
        }
        .onChange(of: store.unlocked) { _, unlocked in if !unlocked { clearSensitiveState() } }
        .onChange(of: phase) { _, value in if value == .background { clearSensitiveState() } }
        .onDisappear { clearSensitiveState() }
        .onChange(of: record?.modified) { _, _ in reveal = false }
    }
    private enum SecretAction { case reveal, copy, edit }
    private func authorize(_ action: SecretAction) {
        guard !authorizing, let record, store.unlocked else { return }
        authorizing = true
        let expected = record.modified
        accessTask = Task { @MainActor in
            defer { authorizing = false }
            do {
                try await store.authorizeSensitiveAccess()
                guard !Task.isCancelled, store.unlocked,
                      let current = self.record, current.modified == expected else { return }
                switch action {
                case .reveal: reveal = true
                case .copy: copy(current.password)
                case .edit: editing = current
                }
            } catch {
                if !Task.isCancelled { message = sidText("Подтверждение доступа не выполнено.", "Access was not confirmed.") }
            }
        }
    }
    private func clearSensitiveState() {
        accessTask?.cancel(); accessTask = nil; reveal = false; editing = nil; deleting = false; exportDocument = nil; exporting = false; message = nil

    }
    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.footnote).foregroundStyle(WalletTheme.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
    private func copy(_ text: String) {
        guard store.unlocked else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
        message = sidText("Скопировано на 30 секунд. Передача на другие устройства отключена.", "Copied for 30 seconds. Cross-device clipboard is disabled.")
    }
}

private struct SIDPDFView: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView(); view.autoScales = true; view.document = PDFDocument(data: data)
        return view
    }
    final class Coordinator { var data: Data? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func updateUIView(_ uiView: PDFView, context: Context) {
        if context.coordinator.data != data {
            context.coordinator.data = data
            uiView.document = PDFDocument(data: data)
        }
    }
    static func dismantleUIView(_ uiView: PDFView, coordinator: Coordinator) {
        uiView.document = nil; coordinator.data = nil
    }
}

private struct SIDSettingsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            SIDPage {
                Text(sidText("Защита и доступ", "Protection and access")).font(.largeTitle.weight(.semibold))
                WalletCard {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(sidText("Face ID / код-пароль устройства", "Face ID / device passcode"), systemImage: "faceid")
                        Divider()
                        Label(sidText("Блокировка при уходе в фон", "Lock when app enters background"), systemImage: "lock")
                        Divider()
                        Label(sidText("Зашифрованное хранение на устройстве", "Encrypted on-device storage"), systemImage: "iphone")
                    }
                }
                if store.binding != nil {
                    NavigationLink(sidText("Восстановление через Spyder ID", "Spyder ID recovery")) { SpyderSeedBackupView().environmentObject(store) }
                        .frame(minHeight: 44)
                }
                NavigationLink(sidText("Резервная копия и восстановление", "Backup and restore")) { SIDBackupView().environmentObject(store) }
                    .frame(minHeight: 44)
                NavigationLink(sidText("Помощник для документов", "Document assistant")) { SIDAssistantSettings() }
                    .frame(minHeight: 44)
                WalletCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(sidText("Расширения iOS", "iOS extensions")).font(.headline)
                        Text(sidText("Автозаполнение, Safari и системное меню «Поделиться» временно недоступны в этой версии. Сохранённые данные остаются в сейфе Spyder ID.", "AutoFill, Safari and the system Share extension are temporarily unavailable in this version. Saved data remains in the Spyder ID vault."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                Button(sidText("Заблокировать сейф", "Lock vault")) { store.lock(); dismiss() }
                    .buttonStyle(SpyderActionButtonStyle())
            }.navigationTitle(sidText("Настройки", "Settings"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { dismiss() } } }
        }.tint(WalletTheme.ink).privacySensitive().modifier(SIDPrivacyShield())
    }
}
