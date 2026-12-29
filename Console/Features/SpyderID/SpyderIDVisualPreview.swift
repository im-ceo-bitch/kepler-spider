import SwiftUI
import NativeComposerKit
import UIKit
import UniformTypeIdentifiers
import PDFKit
import AuthenticationServices
import PhotosUI
import VisionKit

// Kept source-compatible with the stage-one WalletHomeView entry point.
struct SpyderIDPreviewEntry: View {
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("spyder pass").font(.title2.weight(.semibold))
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
    @State private var recording = false
    private var obscured: Bool { recording }
    func body(content: Content) -> some View {
        content
            .accessibilityHidden(obscured)
            .allowsHitTesting(!obscured)
            .overlay {
                if obscured {
                    WalletTheme.canvas.ignoresSafeArea()
                        .overlay(Image(systemName: "lock.fill").font(.largeTitle))
                }
            }
            .onAppear { recording = UIScreen.main.isCaptured }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in recording = UIScreen.main.isCaptured }
    }
}

struct SIDPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24, content: content)
                .padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
    }
}

enum SIDVaultRoute: Hashable {
#if SPY_EXPERIMENTAL
    case spyFiles
#endif
    case library, catalog(SpyderIDKind?), passkeys, record(UUID), chat, capture, smart(PassSmartCategory), collections, collection(String), data, backup, security, cloud, drive
}

struct SpyderIDVisualPreview: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var store: SpyderIDStore
    let openChat: Bool
    let tabRoot: Bool
    let quickRequest: PassQuickRouter.Request?
    let onRootAvailability: ((Bool) -> Void)?
    init(openChat: Bool = false, tabRoot: Bool = false, quickRequest: PassQuickRouter.Request? = nil, onRootAvailability: ((Bool) -> Void)? = nil, store: SpyderIDStore) {
        self.store = store
        self.openChat = openChat; self.tabRoot = tabRoot; self.quickRequest = quickRequest; self.onRootAvailability = onRootAvailability
    }
    private enum Entry {
        case library, search, chooseKind, create(SpyderIDKind), assistant
    }

    @State private var handledQuickID: UUID?
    @State private var pending = SpyderPassEntry<Entry>()
    @State private var unlockJob: Task<Void, Never>?
    @State private var choosingKind = false
    @State private var query = ""
    @State private var path: [SIDVaultRoute] = []
    @State private var editor: SpyderIDRecord?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var unlocking: Bool { store.busy || unlockJob != nil }
    private var menuRootAvailable: Bool { tabRoot && path.isEmpty && editor == nil && !choosingKind && !unlocking }
    private var addTitle: String { sidText("Добавить запись", "Add item", "Yozuv qo‘shish") }
    private var vaultTitle: String { "Spider Pass" }

    var body: some View {
        // A concrete container owns lifecycle. Never mount a navigation stack
        // containing sensitive destinations before the vault lease is verified.
        ZStack {
            if store.authorizedVault {
                NavigationStack(path: $path) {
                    SIDPage { vault }
                        .environmentObject(store)
                        .scrollDismissesKeyboard(.interactively)
                        .onAppear { SpyderPassUnlockTrace.mark("home-mounted") }
                        .navigationTitle(tabRoot ? "" : "Spider Pass")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                if tabRoot { SpyderRootHeader(title: vaultTitle) }
                                else { closeButton }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button(action: reset) { Image(systemName: "lock").frame(minWidth: 44, minHeight: 44) }
                                    .accessibilityLabel(sidText("Заблокировать сейф", "Lock vault", "Seyfni qulflash"))
                                    .accessibilityIdentifier("pass.lock")
                            }
                            if tabRoot {
                                ToolbarItem(placement: .topBarTrailing) { SpyderRootMark() }
                            }
                        }
                        .navigationDestination(for: SIDVaultRoute.self) { route in
                            destination(route)
                                .environmentObject(store)
                                .toolbar(.hidden, for: .tabBar)
                                .toolbar(.visible, for: .navigationBar)
                        }
                }
            } else {
                SIDPage {
                    if tabRoot { SpyderRootInlineHeader(title: vaultTitle) }
                    else { closeButton }
                    locked
                }
            }
        }
        .tint(WalletTheme.ink)
        .onChange(of: menuRootAvailable, initial: true) { _, available in onRootAvailability?(available) }
        .privacySensitive().modifier(SIDPrivacyShield()).spyderConcealWhenInactive()
        .sheet(item: $editor) { value in
            if store.authorizedVault {
                SIDEditView(initial: value).environmentObject(store).environmentObject(wallet).spyderNativeSheetChrome()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { reset() }
            if phase == .active { resumeEntry() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            if UIScreen.main.isCaptured { cancelOpeningForCapture() }
        }
        .onChange(of: store.unlocked) { _, unlocked in
            if !unlocked { clearRoutes() }
            else { finishEntry() }
        }
        .onChange(of: quickRequest) { _, _ in resumeEntry() }
        .onDisappear {
            onRootAvailability?(false)
            unlockJob?.cancel()
            unlockJob = nil
            pending.cancel()
            if !tabRoot || !store.unlocked { store.lock() }
        }
        .onAppear { resumeEntry() }
        .onChange(of: wallet.unlocked) { _, open in if !open { reset() } }
        .onChange(of: wallet.identityBinding) { _, binding in
            if store.unlocked && store.binding != binding { reset() }
        }
        .onChange(of: wallet.identitySessionEpoch) { _, epoch in
            if !store.matchesWalletEpoch(epoch) { reset() }
        }
    }

    @ViewBuilder private func destination(_ route: SIDVaultRoute) -> some View {
        switch route {
        case .library: SIDCatalogPage(category: nil)
        case .catalog(let kind): SIDCatalogPage(category: kind)
        case .passkeys: SIDCatalogPage(category: nil, passkeysOnly: true)
        case .record(let id): SIDRecordView(id: id)
        case .chat: SpyderVaultChatView()
        case .capture: SpyderVaultChatView(initialMode: .capture)
        case .smart(let smart): SIDCatalogPage(category: nil, smart: smart)
        case .collections: SIDPassCollectionsView()
        case .collection(let label): SIDCatalogPage(category: nil, collection: label)
        case .data: SpyderPassDataView()
        case .backup: PassTransferView()
        case .cloud: PassCloudView()
        case .drive: PassDriveView()
        case .security: SIDSettingsView().environmentObject(wallet)
#if SPY_EXPERIMENTAL
        case .spyFiles: SpyFileView().environmentObject(wallet)
#endif
        }
    }

    private var closeButton: some View {
        Button(sidText("Закрыть", "Close", "Yopish")) { reset(); dismiss() }.frame(minHeight: 44)
    }

    private func openVault(_ action: Entry, requestedAt: Date = Date()) {
        guard !unlocking, scenePhase == .active, editor == nil, path.isEmpty,
              wallet.sessionReady, wallet.unlocked, !UIScreen.main.isCaptured else { return }
        let session = store.passSession
        guard pending.begin(action, session: session, requestedAt: requestedAt) else { return }
        if store.authorizedVault { finishEntry(); return }

        let ticket: SpyderPassOpenTicket
        do { ticket = try wallet.passOpenTicket() }
        catch { pending.cancel(); store.error = error.localizedDescription; return }
        unlockJob = Task { @MainActor in
            guard !Task.isCancelled, store.passSession == session else { return }
            guard !UIScreen.main.isCaptured else { cancelOpeningForCapture(); return }
            let access = wallet
            await store.unlock(accounts: ticket.accounts, epoch: ticket.epoch, currentEpoch: { [weak access] in
                guard let access, access.sessionReady, access.unlocked else { return nil }
                return access.identitySessionEpoch
            }) { binding in
                guard !Task.isCancelled, !UIScreen.main.isCaptured, store.passSession == session else { return false }
                guard wallet.canPublishPass(ticket, binding: binding, foreground: scenePhase != .background) else { return false }
                // The first verified binding may advance the wallet epoch.
                wallet.refreshIdentityBinding()
                return wallet.identityBinding == binding
            }
            guard !Task.isCancelled, store.passSession == session else { return }
            unlockJob = nil
            if store.authorizedVault { finishEntry() }
            else { pending.cancel() }
        }
    }

    private func finishEntry() {
        guard let action = pending.take(session: store.passSession, authorized: store.authorizedVault,
                                       active: scenePhase == .active, captured: UIScreen.main.isCaptured) else { return }
        switch action {
        case .library: break
        case .search: path = [.catalog(nil)]
        case .chooseKind: choosingKind = true
        case .create(let kind): editor = SpyderIDRecord(kind: kind)
        case .assistant: path = [.chat]
        }
    }

    private func resumeEntry() {
        guard scenePhase == .active else { return }
        finishEntry()
        guard let request = quickRequest, request.id != handledQuickID else { return }
        // Do not replace an open editor, confirmation or an in-flight unlock.
        handledQuickID = request.id
        guard !choosingKind, SpyderPassEntry<Entry>.isRecent(request.date) else { return }
        switch request.mode {
        case .library: openVault(.library, requestedAt: request.date)
        case .search: openVault(.search, requestedAt: request.date)
        case .capture: openVault(.chooseKind, requestedAt: request.date)
        }
    }

    private func cancelOpeningForCapture() {
        pending.cancel()
        choosingKind = false
        // The shield preserves an open draft. Invalidate only a pending authentication.
        guard unlockJob != nil else { return }
        unlockJob?.cancel()
        unlockJob = nil
        if !store.unlocked { store.lock() }
    }

    private func clearRoutes() {
        unlockJob?.cancel()
        unlockJob = nil
        pending.cancel()
        editor = nil
        choosingKind = false
        path = []
        query = ""
    }
    private func reset() {
        clearRoutes()
        store.lock()
    }

    private var locked: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.shield").font(.largeTitle).foregroundStyle(WalletTheme.secondary)
                .accessibilityHidden(true)
            Text(sidText("Пароли, документы и заметки", "Passwords, documents and notes", "Parollar, hujjatlar va qaydlar"))
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Для доступа к записям подтверди личность на этом устройстве.",
                         "Verify your identity on this device to access your items.",
                         "Yozuvlarni ochish uchun shu qurilmada shaxsingizni tasdiqlang."))
                .foregroundStyle(WalletTheme.secondary)
            VStack(spacing: 12) {
                Button {
                    openVault(openChat && !tabRoot ? .assistant : .library)
                } label: {
                    if unlocking {
                        ProgressView().tint(WalletTheme.contrast)
                            .accessibilityLabel(sidText("Открываем сейф", "Opening vault", "Seyf ochilmoqda"))
                    } else {
                        Label(sidText("Открыть сейф", "Open vault", "Seyfni ochish"), systemImage: "lock.open")
                    }
                }.buttonStyle(SpyderActionButtonStyle()).disabled(unlocking)
                    .accessibilityIdentifier("pass.open")
                if unlocking {
                    Button(sidText("Отмена", "Cancel", "Bekor qilish"), action: reset)
                        .buttonStyle(SpyderActionButtonStyle(.tertiary))
                } else { addButton(.secondary) }
            }
            if let error = store.error {
                Text(error).font(.footnote).foregroundStyle(WalletTheme.accentText)
                    .accessibilityIdentifier("pass.open.error")
            }
        }.multilineTextAlignment(.center).frame(maxWidth: 420).frame(maxWidth: .infinity).padding(.vertical, 24)
    }

    private func addButton(_ style: SpyderActionKind) -> some View {
        Button { choosingKind = true } label: {
            Label(addTitle, systemImage: "plus")
        }
        .buttonStyle(SpyderActionButtonStyle(style))
        .accessibilityIdentifier("pass.add")
        .confirmationDialog(addTitle, isPresented: $choosingKind, titleVisibility: .visible) {
            Button(sidText("Пароль", "Password", "Parol")) { openVault(.create(.passwords)) }
            Button(sidText("Документ", "Document", "Hujjat")) { openVault(.create(.documents)) }
            Button(sidText("Заметка", "Note", "Qayd")) { openVault(.create(.notes)) }
            Button(sidText("Отмена", "Cancel", "Bekor qilish"), role: .cancel) {}
        }
    }

    @ViewBuilder private var vault: some View {
        SpyderVaultSearchField(query: $query,
                               prompt: sidText("Поиск в сейфе", "Search vault", "Seyfdan qidirish"),
                               clearAccessibilityLabel: sidText("Очистить поиск", "Clear search", "Qidiruvni tozalash"))
            .accessibilityIdentifier("pass.search")
        if searching {
            SIDRecordList(items: SIDVaultCatalog.match(store.records, category: nil, query: query),
                          emptyDescription: sidText("Попробуй другое название или сайт.", "Try a different name or website.", "Boshqa nom yoki saytni kiriting."))
        } else {
            addButton(.primary)
            if store.records.isEmpty {
                Text(sidText("Здесь появятся сохранённые записи. Для переноса из другого сейфа открой «Данные и резервные копии».",
                             "Your saved items will appear here. Open Data and backups to import an existing vault.",
                             "Saqlangan yozuvlar shu yerda ko‘rinadi. Boshqa seyfdan ko‘chirish uchun ma’lumotlar va zaxira nusxalar bo‘limini oching."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            } else {
                recentItems
                categories
            }
            tools
        }
        if let error = store.error { Text(error).font(.footnote).foregroundStyle(WalletTheme.accentText) }
    }

    private var recentItems: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(sidText("Недавние", "Recent", "Oxirgilar")).font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                NavigationLink(value: SIDVaultRoute.catalog(nil)) {
                    Text(sidText("Все записи", "All items", "Barcha yozuvlar"))
                        .font(.subheadline.weight(.medium)).foregroundStyle(WalletTheme.accentText)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("pass.all")
            }
            SIDRecordList(items: Array(SIDVaultCatalog.match(store.records, category: nil, query: "").prefix(5)))
        }
    }

    private var categories: some View {
        let counts = SIDCategoryCounts(store.records)
        return LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] :
                            [GridItem(.adaptive(minimum: 140), spacing: 12)], spacing: 12) {
            ForEach(SpyderIDKind.allCases) { kind in
                NavigationLink(value: SIDVaultRoute.catalog(kind)) {
                    categoryTile(kind.passTitle, symbol: kind.symbol, count: counts.kinds[kind, default: 0])
                }.buttonStyle(.plain)
            }
            ForEach(PassSmartCategory.allCases.filter { counts.smart[$0] != nil }) { kind in
                NavigationLink(value: SIDVaultRoute.smart(kind)) {
                    categoryTile(kind.passTitle, symbol: kind.symbol, count: counts.smart[kind, default: 0])
                }.buttonStyle(.plain)
            }
            if counts.passkeys > 0 {
                NavigationLink(value: SIDVaultRoute.passkeys) {
                    categoryTile(sidText("Ключи входа", "Passkeys", "Kirish kalitlari"),
                                 symbol: "person.badge.key.fill", count: counts.passkeys)
                }.buttonStyle(.plain)
            }
        }
    }

    private var tools: some View {
        WalletCard {
            VStack(spacing: 0) {
                tool(.data, sidText("Данные и резервные копии", "Data and backups", "Ma’lumotlar va zaxira nusxalar"), "externaldrive")
                Divider()
                tool(.security, sidText("Безопасность", "Security", "Xavfsizlik"), "shield")
                Divider()
                tool(.collections, sidText("Коллекции и проекты", "Collections and projects", "To‘plamlar va loyihalar"), "folder")
                Divider()
                tool(.chat, "Pass Intelligence", "bubble.left.and.bubble.right")
                    .accessibilityIdentifier("pass.intelligence")
#if SPY_EXPERIMENTAL
                Divider()
                tool(.spyFiles, sidText("SPY-файлы", "SPY files", "SPY fayllari"), "doc.badge.lock")
#endif
            }
        }
    }

    private func tool(_ route: SIDVaultRoute, _ title: String, _ symbol: String) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                Label(title, systemImage: symbol)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
            }.padding(.vertical, 4).frame(minHeight: 52).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func categoryTile(_ title: String, symbol: String, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: symbol).font(.title2).foregroundStyle(WalletTheme.accentText)
                Spacer(); Text(String(count)).font(.title3.weight(.semibold)).monospacedDigit()
            }
            Text(title).font(.headline)
        }.padding(16).frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
            .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
            .accessibilityElement(children: .combine)
    }
}

private extension SpyderIDKind {
    var passTitle: String {
        switch self {
        case .passwords: return sidText("Пароли", "Passwords", "Parollar")
        case .documents: return sidText("Документы", "Documents", "Hujjatlar")
        case .notes: return sidText("Заметки", "Notes", "Qaydlar")
        }
    }
}

private extension PassSmartCategory {
    var passTitle: String {
        switch self {
        case .api: return sidText("API-ключи", "API keys", "API kalitlari")
        case .crypto: return sidText("Криптоключи", "Crypto keys", "Kripto kalitlar")
        case .identity: return sidText("Личные документы", "Identity documents", "Shaxsiy hujjatlar")
        case .media: return sidText("Медиа", "Media", "Media")
        }
    }
}

private struct SIDCategoryCounts {
    var kinds: [SpyderIDKind: Int] = [:]
    var smart: [PassSmartCategory: Int] = [:]
    var passkeys = 0

    init(_ items: [SpyderIDRecord]) {
        for item in items {
            if item.passkey != nil { passkeys += 1; continue }
            kinds[item.kind, default: 0] += 1
            for category in PassSmartCategory.allCases where category.contains(item) {
                smart[category, default: 0] += 1
            }
        }
    }
}

private struct SIDVaultCatalog {
    static func match(_ records: [SpyderIDRecord], category: SpyderIDKind?, query: String, passkeysOnly: Bool = false) -> [SpyderIDRecord] {
        let scoped = records.filter { item in
            passkeysOnly ? item.passkey != nil : (category == nil || (item.kind == category && item.passkey == nil))
        }
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return scoped.sorted { $0.modified > $1.modified } }
        return PassSearch.results(scoped, query: query)
    }
}

struct SIDCatalogPage: View {
    @EnvironmentObject private var store: SpyderIDStore
    let category: SpyderIDKind?
    var passkeysOnly = false
    var smart: PassSmartCategory? = nil
    var collection: String? = nil
    init(category: SpyderIDKind?, passkeysOnly: Bool = false, smart: PassSmartCategory? = nil, collection: String? = nil) {
        self.category = category; self.passkeysOnly = passkeysOnly; self.smart = smart; self.collection = collection
    }
    private var scopedRecords: [SpyderIDRecord] {
        store.records.filter { item in
            if let smart { return smart.contains(item) }
            if let collection { return item.categoryLabel?.trimmingCharacters(in: .whitespacesAndNewlines) == collection }
            return true
        }
    }
    @State private var query = ""
    @State private var editor: SpyderIDRecord?
    private var title: String {
        if passkeysOnly { return sidText("Ключи входа", "Passkeys", "Kirish kalitlari") }
        return smart?.passTitle ?? collection ?? category?.passTitle ?? sidText("Все записи", "All items", "Barcha yozuvlar")
    }
    private func create(_ kind: SpyderIDKind) {
        guard store.authorizedVault, !passkeysOnly, editor == nil else { return }
        var record = SpyderIDRecord(kind: kind)
        if let collection { record.categoryLabel = collection }
        editor = record
    }
    private var addIcon: some View {
        Image(systemName: "plus").foregroundStyle(WalletTheme.ink).frame(minWidth: 44, minHeight: 44)
            .accessibilityLabel(sidText("Добавить запись", "Add item", "Yozuv qo‘shish"))
    }
    var body: some View {
        SIDPage {
            if store.authorizedVault {
                SpyderVaultSearchField(query: $query, prompt: sidText("Поиск в хранилище", "Search vault", "Seyfdan qidirish"),
                    clearAccessibilityLabel: sidText("Очистить поиск", "Clear search", "Qidiruvni tozalash"))
                if passkeysOnly {
                    Label(PassSystemExtensions.autoFillInstalled ? sidText("Создавайте ключи через системное автозаполнение.", "Create passkeys through system AutoFill.") : sidText("Существующие ключи. Создание через системное расширение пока недоступно.", "Existing keys. Creation through the system extension is currently unavailable."), systemImage: "info.circle")
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                SIDRecordList(items: SIDVaultCatalog.match(scopedRecords, category: category, query: query, passkeysOnly: passkeysOnly),
                              emptyDescription: passkeysOnly ? sidText("Нет сохранённых ключей, соответствующих поиску.", "No saved keys match this search.") : sidText("Добавьте запись или измените поиск.", "Add an item or change your search.", "Yozuv qo‘shing yoki boshqa so‘rov kiriting."))
            }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.authorizedVault && !passkeysOnly {
                        if let category {
                            Button { create(category) } label: { addIcon }
                        } else if let smart {
                            Button {
                                guard store.authorizedVault, editor == nil else { return }
                                editor = smart.newRecord()
                            } label: { addIcon }
                        } else {
                            Menu {
                                Button(sidText("Пароль", "Password", "Parol")) { create(.passwords) }
                                Button(sidText("Документ", "Document", "Hujjat")) { create(.documents) }
                                Button(sidText("Заметка", "Note", "Qayd")) { create(.notes) }
                            } label: { addIcon }
                        }
                    }
                }
            }
            .sheet(item: $editor) { value in
                if store.authorizedVault { SIDEditView(initial: value).environmentObject(store).spyderNativeSheetChrome() }
            }
            .onChange(of: store.unlocked) { _, open in if !open { query = ""; editor = nil } }
            .privacySensitive().modifier(SIDPrivacyShield())
    }
}

private struct SIDPassCollectionsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    private var labels: [String] {
        Set(store.records.compactMap { $0.categoryLabel?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    var body: some View {
        SIDPage {
            Text(sidText("Коллекции и проекты", "Collections and projects", "To‘plamlar va loyihalar")).font(.largeTitle.bold())
            Text(sidText("Назначьте записи категорию или название проекта в редакторе. Коллекции объединяют записи без копирования файлов.", "Assign a category or project name in the editor. Collections group items without copying files.", "Yozuvga toifa yoki loyiha nomini bering. Yozuvlar fayllarni nusxalamasdan guruhlanadi.")).foregroundStyle(WalletTheme.secondary)
            if labels.isEmpty { ContentUnavailableView(sidText("Нет коллекций", "No collections", "To‘plamlar yo‘q"), systemImage: "folder") }
            ForEach(labels, id: \.self) { label in
                NavigationLink(value: SIDVaultRoute.collection(label)) {
                    HStack { Image(systemName: "folder.fill").foregroundStyle(WalletTheme.accentText); Text(label).font(.headline); Spacer(); Text(String(store.records.filter { $0.categoryLabel?.trimmingCharacters(in: .whitespacesAndNewlines) == label }.count)).foregroundStyle(WalletTheme.secondary); Image(systemName: "chevron.right") }
                        .padding(16).frame(minHeight: 64).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                }.buttonStyle(.plain)
            }
        }.navigationTitle(sidText("Коллекции", "Collections", "To‘plamlar")).navigationBarTitleDisplayMode(.inline).privacySensitive().modifier(SIDPrivacyShield())
    }
}

private struct SIDRecordList: View {
    let items: [SpyderIDRecord]
    var emptyDescription = sidText("Добавьте запись или измените поиск.", "Add an item or change your search.", "Yozuv qo‘shing yoki boshqa so‘rov kiriting.")
    var body: some View {
        if items.isEmpty {
            ContentUnavailableView(sidText("Нет записей", "No items", "Yozuvlar yo‘q"), systemImage: "lock", description: Text(emptyDescription))
        } else {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    NavigationLink(value: SIDVaultRoute.record(item.id)) {
                        HStack(spacing: 12) {
                            PassBrandIcon(brand: PassBrand.resolve(website: item.website, category: item.categoryLabel, title: item.title), symbol: item.passkey == nil ? item.kind.symbol : "person.badge.key.fill", size: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title + (item.isDraft == true ? " · " + sidText("Черновик", "Draft", "Qoralama") : "")).font(.headline)
                                Text(item.kind == .passwords ? item.username : (item.fileName ?? item.kind.passTitle)).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                            }
                            Spacer(minLength: 4); Image(systemName: "chevron.forward").font(.caption).foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
                        }.padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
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
    @Environment(\.scenePhase) private var phase
    @State private var editorSession: UUID?
    @State private var saving = false
    @State private var importer = false
    @State private var error: String?
    @State private var processing = false
    @State private var ocrTask: Task<Void, Never>?
    @State private var mediaTask: Task<Void, Never>?
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var scanning = false
    @State private var scanSession: UUID?
    @State private var importID: UUID?
    private var importing: Bool { importID != nil }
    private let replacingExisting: Bool
    init(initial: SpyderIDRecord, replacingExisting: Bool = false) { _value = State(initialValue: initial); self.replacingExisting = replacingExisting }
    private var currentEditor: Bool {
        store.authorizedVault && editorSession == store.passSession
    }
    private func commit() {
        guard currentEditor, phase == .active, !saving, !processing, !importing, !UIScreen.main.isCaptured else { return }
        guard !value.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = sidText("Укажи название записи.", "Enter an item title.", "Yozuv nomini kiriting.")
            return
        }
        if value.kind == .passwords, value.passkey == nil, value.username.isEmpty || value.password.isEmpty {
            error = sidText("Заполни логин и пароль.", "Enter a username and password.", "Login va parolni kiriting.")
            return
        }
        if value.kind == .documents, value.fileData == nil {
            error = sidText("Выбери файл или отсканируй документ.", "Choose a file or scan a document.", "Faylni tanlang yoki hujjatni skanerlang.")
            return
        }
        if value.kind == .notes, value.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = sidText("Введи текст заметки.", "Enter the note text.", "Qayd matnini kiriting.")
            return
        }
        saving = true
        do {
            try store.save(value, replacingExisting: replacingExisting)
            dismiss()
        } catch {
            self.error = error.localizedDescription
            saving = false
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NativePrivateField(sidText("Название", "Title", "Nomi"), text: $value.title)
                    NativePrivateField(sidText("Описание для поиска (без секретов)", "Search description (no secrets)", "Qidirish uchun tavsif (maxfiy ma’lumotsiz)"), text: Binding(get: { value.searchDescription ?? "" }, set: { value.searchDescription = $0 }), singleLine: false)
                    if value.kind != .documents { NativePrivateField(sidText("Категория или проект", "Category or project", "Toifa yoki loyiha"), text: Binding(get: { value.categoryLabel ?? "" }, set: { value.categoryLabel = $0 })) }
                    if let passkey = value.passkey {
                        Label("Passkey", systemImage: "person.badge.key.fill")
                        Text(passkey.relyingParty)
                        Text(value.username)
                        Text(sidText("Ключ и привязку к сайту нельзя изменять вручную.", "The key and website binding cannot be edited manually.")).font(.footnote)
                    } else if value.kind == .passwords {
                        NativePrivateField(sidText("Сайт", "Website", "Sayt"), text: $value.website, keyboardType: .URL)
                        NativePrivateField(sidText("Логин", "Username", "Login"), text: $value.username)
                        SecureField(sidText("Пароль", "Password", "Parol"), text: $value.password).textContentType(.newPassword)
                        Button(sidText("Создать надёжный пароль", "Generate a strong password", "Ishonchli parol yaratish")) {
                            do { value.password = try SpyderIDCodec.password() } catch { self.error = error.localizedDescription }
                        }
                    } else if value.kind == .documents {
                        if let name = value.fileName { Label(name, systemImage: "doc") }
                        NativePrivateField(sidText("Категория", "Category", "Toifa"), text: Binding(get: { value.categoryLabel ?? "" }, set: { value.categoryLabel = $0 }))
                        attachmentControls
                        Text(sidText("Не больше 10 МБ. Файл будет зашифрован внутри сейфа.", "Up to 10 MB. The file will be encrypted inside the vault.", "10 MB gacha. Fayl seyfda shifrlanadi."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                Section(sidText("Заметка", "Note", "Qayd")) {
                    if value.kind == .notes {
                        Toggle(sidText("Секретная запись", "Secret record", "Maxfiy yozuv"), isOn: Binding(get: { value.sensitiveNote }, set: { value.privateNote = $0 }))
                        Text(sidText("Обычные заметки доступны локальному поиску. Секретные — только по названию и описанию.", "Regular notes are included in local search. Secret notes are searchable only by title and description.", "Oddiy qaydlar matn bo‘yicha, maxfiylari faqat nomi va tavsifi bo‘yicha qidiriladi.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                    if value.sensitiveNote {
                        SecureField(sidText("Секретный текст", "Secret text", "Maxfiy matn"), text: $value.note).autocorrectionDisabled().textInputAutocapitalization(.never)
                    } else {
                        NativePrivateField(sidText("Текст заметки", "Note text", "Qayd matni"), text: $value.note, minimumHeight: 120, maximumHeight: 220, singleLine: false)
                    }
                }
                if value.kind == .documents {
                    Section(sidText("Помощник", "Assistant", "Yordamchi")) {
                        Button(sidText("Распознать текст на устройстве", "Recognize text on device", "Matnni qurilmada aniqlash")) {
                            guard currentEditor, let data = value.fileData else { return }; processing = true
                            let session = store.passSession
                            ocrTask?.cancel()
                            ocrTask = Task { @MainActor in
                                defer { processing = false }
                                do {
                                    let text = try await SIDAssistant.extract(data)
                                    guard currentEditor, store.passSession == session, !Task.isCancelled, value.fileData == data else { return }
                                    if text.isEmpty { error = sidText("Текст не найден. Документ можно сохранить без распознавания.", "No text found. You can save the document without recognition.") }
                                    else { value.recognizedText = text }
                                } catch { if !Task.isCancelled, store.unlocked, store.passSession == session { self.error = error.localizedDescription } }
                            }
                        }.disabled(processing || importing || value.fileData == nil)
                        if processing { ProgressView() }
                        if let text = value.recognizedText { Text(sidText("Распознано символов", "Recognized characters") + ": " + String(text.count)); Button(sidText("Удалить распознанный текст", "Remove recognized text")) { value.recognizedText = nil } }
                    }
                }
            }
            .navigationTitle(value.kind.passTitle).navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(sidText("Отмена", "Cancel", "Bekor qilish"), action: clearEditor)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sidText("Сохранить", "Save", "Saqlash"), action: commit)
                        .disabled(!currentEditor || saving || processing || importing)
                        .accessibilityIdentifier("pass.editor.save")
                }
            }
            .safeAreaInset(edge: .top) {
                if let error {
                    Text(error).foregroundStyle(WalletTheme.accentText).font(.footnote)
                        .padding(.horizontal, WalletTheme.pageInset).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading).background(WalletTheme.canvas)
                }
            }
        }.tint(WalletTheme.ink).privacySensitive().modifier(SIDPrivacyShield()).spyderConcealWhenInactive()
        .onAppear {
            guard store.authorizedVault else { dismiss(); return }
            if editorSession == nil { editorSession = store.passSession }
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.pdf, .image]) { result in
            attach { try await PassAttachment.file(result.get()) }
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            attach {
                guard let photo = try await item.loadTransferable(type: PassAttachment.self) else {
                    throw SpyderIDFailure.invalidRecord
                }
                return photo
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            PassDocumentScanner { result in
                scanning = false
                defer { scanSession = nil }
                guard scanSession == store.passSession, let result else { return }
                attach { try await PassAttachment.scanned(result.get()) }
            }.ignoresSafeArea()
        }
        .onChange(of: store.unlocked) { _, unlocked in if !unlocked { clearEditor() } }
        .onChange(of: store.passSession) { _, session in if editorSession != session { clearEditor() } }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            if UIScreen.main.isCaptured {
                cancelImport()
                importer = false
                scanning = false
                scanSession = nil
            }
        }
        .onDisappear { ocrTask?.cancel(); cancelImport() }
    }

    @ViewBuilder private var attachmentControls: some View {
        if importing {
            ProgressView(sidText("Готовим вложение", "Preparing attachment", "Ilova tayyorlanmoqda"))
                .accessibilityIdentifier("pass.attachment.progress")
            Button(sidText("Отменить импорт", "Cancel import", "Importni bekor qilish"), action: cancelImport)
                .frame(minHeight: 44)
                .accessibilityIdentifier("pass.attachment.cancel")
        } else {
            Group {
                Button(sidText("Выбрать PDF или изображение", "Choose PDF or image", "PDF yoki rasm tanlash")) {
                    importer = true
                }
                PhotosPicker(selection: $selectedPhoto, matching: .images, preferredItemEncoding: .current) {
                    Label(sidText("Выбрать фото", "Choose photo", "Surat tanlash"), systemImage: "photo")
                }
                if VNDocumentCameraViewController.isSupported {
                    Button {
                        scanSession = store.passSession
                        scanning = true
                    } label: {
                        Label(sidText("Сканировать документ", "Scan document", "Hujjatni skanerlash"), systemImage: "doc.viewfinder")
                    }
                }
            }.disabled(processing || saving || !currentEditor)
        }
    }

    private func clearEditor() {
        editorSession = nil
        ocrTask?.cancel()
        cancelImport()
        importer = false
        scanning = false
        scanSession = nil
        value = SpyderIDRecord(kind: value.kind)
        dismiss()
    }

    private func cancelImport() {
        mediaTask?.cancel()
        mediaTask = nil
        importID = nil
        selectedPhoto = nil
    }

    private func attach(_ load: @escaping @MainActor () async throws -> PassAttachment) {
        guard currentEditor, !importing, !processing, !saving, phase != .background, !UIScreen.main.isCaptured else { return }
        let session = store.passSession
        let id = UUID()
        importID = id
        error = nil
        mediaTask = Task { @MainActor in
            // Cancellation permits an immediate retry, even while a provider finishes its last read.
            defer {
                if importID == id {
                    mediaTask = nil
                    importID = nil
                    selectedPhoto = nil
                }
            }
            guard !Task.isCancelled, importID == id, currentEditor, store.passSession == session else { return }
            do {
                let attachment = try await load()
                guard !Task.isCancelled, importID == id, currentEditor, store.passSession == session,
                      phase != .background, !UIScreen.main.isCaptured else { return }
                value.fileData = attachment.data
                value.fileName = attachment.name
                value.recognizedText = nil
                if value.title.isEmpty { value.title = attachment.suggestedTitle }
            } catch {
                guard !Task.isCancelled, importID == id, currentEditor, store.passSession == session,
                      !(error is CancellationError) else { return }
                if case SpyderIDFailure.tooLarge = error {
                    self.error = sidText("Выбери файл до 10 МБ или отсканируй меньше страниц (до 10).",
                                         "Choose a file up to 10 MB or scan fewer pages (up to 10).",
                                         "10 MB gacha fayl tanlang yoki kamroq sahifa skanerlang (10 tagacha).")
                } else {
                    self.error = sidText("Не удалось открыть вложение. Попробуй ещё раз или выбери другой PDF или изображение.",
                                         "Couldn’t open the attachment. Try again or choose another PDF or image.",
                                         "Ilovani ochib bo‘lmadi. Qayta urinib ko‘ring yoki boshqa PDF yoki rasm tanlang.")
                }
            }
        }
    }
}

struct SIDRecordView: View {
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
                    PassBrandIcon(brand: PassBrand.resolve(website: record.website, category: record.categoryLabel, title: record.title), symbol: record.passkey == nil ? record.kind.symbol : "person.badge.key.fill", size: 64)
                    Text(record.title).font(.title.weight(.semibold))
                    Text(record.kind.passTitle).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }.frame(maxWidth: .infinity)
                if let passkey = record.passkey {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 18) {
                            Label("Passkey", systemImage: "person.badge.key.fill")
                            detail(sidText("Сайт", "Website", "Sayt"), passkey.relyingParty)
                            detail(sidText("Аккаунт", "Account"), record.username)
                            Text(PassSystemExtensions.autoFillInstalled ? sidText("Ключ сохранён. Включите AutoFill в настройках iOS.", "Key stored. Enable AutoFill in iOS Settings.") : sidText("Ключ сохранён. Системное расширение входа пока недоступно.", "Key is stored. The system sign-in extension is not currently available."))
                            Text(passkey.backedUp ? sidText("Ключ включён в экспортированную или восстановленную копию.", "This key was exported or restored in an encrypted backup.") : sidText("Создайте зашифрованную резервную копию, чтобы не потерять доступ при смене телефона.", "Create an encrypted backup to preserve access when changing phones."))
                                .font(.footnote).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                } else if record.kind == .passwords {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 18) {
                            if !record.website.isEmpty { detail(sidText("Сайт", "Website", "Sayt"), record.website); Divider() }
                            if !record.username.isEmpty { detail(sidText("Логин", "Username", "Login"), record.username); Divider() }
                            HStack {
                                detail(sidText("Пароль", "Password", "Parol"), reveal ? record.password : "••••••••••••")
                                Spacer()
                                Button { if reveal { reveal = false } else { authorize(.reveal) } } label: {
                                    Image(systemName: reveal ? "eye.slash" : "eye").frame(minWidth: 44, minHeight: 44)
                                }.accessibilityLabel(sidText("Показать или скрыть пароль", "Show or hide password")).disabled(authorizing)
                            }
                        }
                    }
                    Button(sidText("Копировать пароль", "Copy password")) { authorize(.copy) }
                        .buttonStyle(SpyderActionButtonStyle()).disabled(authorizing)
                    if !record.username.isEmpty {
                        Button(sidText("Копировать логин", "Copy username")) { copy(record.username) }
                            .buttonStyle(SpyderActionButtonStyle(.secondary))
                    }
                }
                if record.isDraft == true {
                    Text(sidText("Этот пароль создан в Safari. Убедитесь, что регистрация завершена, затем подтвердите сохранение.", "This password was created in Safari. Check that registration completed, then confirm saving."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Подтвердить сохранение", "Confirm saving")) {
                        var confirmed = record; confirmed.isDraft = false
                        do { try store.save(confirmed, replacingExisting: true) } catch { message = error.localizedDescription }
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                }
                if record.fileData != nil && record.sensitiveNote && !reveal {
                    Button(sidText("Открыть вложение", "Unlock attachment")) { authorize(.reveal) }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(authorizing)
                }
                if let data = record.fileData, !record.sensitiveNote || reveal {
                    if PDFDocument(data: data) != nil {
                        SIDPDFView(data: data).frame(height: 420).clipShape(RoundedRectangle(cornerRadius: 16))
                    } else if let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(record.title)
                    } else if PassVideoPreview.supports(record.fileName) {
                        PassVideoPreview(data: data, name: record.fileName ?? "Original.mov")
                    }
                    Text(record.fileName ?? "").font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Экспортировать документ", "Export document")) {
                        exportDocument = SIDTransferDocument(data: data); exporting = true
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                    Text(sidText("Экспортируемая копия не зашифрована сейфом. Вы сами выбираете место сохранения.", "The exported copy is not vault-encrypted. You choose its destination."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                if !record.note.isEmpty {
                    if record.sensitiveNote {
                        WalletCard { VStack(alignment: .leading, spacing: 12) {
                            Text(reveal ? record.note : "••••••••••••")
                            Button(reveal ? sidText("Скрыть", "Hide") : sidText("Показать секрет", "Reveal secret")) { if reveal { reveal = false } else { authorize(.reveal) } }.disabled(authorizing)
                            Button(sidText("Копировать секретный текст", "Copy secret text")) { authorize(.copyNote) }.disabled(authorizing)
                        } }
                    } else { WalletCard { Text(record.note).frame(maxWidth: .infinity, alignment: .leading) } }
                }
                if let text = record.recognizedText, !text.isEmpty, !record.sensitiveNote || reveal { DisclosureGroup(sidText("Распознанный текст", "Recognized text")) { Text(text).font(.footnote) } }
                if let message { Text(message).font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
                Button(sidText("Изменить", "Edit")) { if record.sensitiveNote { authorize(.edit) } else { editing = record } }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(authorizing)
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
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in if UIScreen.main.isCaptured { clearSensitiveState() } }
        .task(id: reveal) {
            guard reveal else { return }
            do { try await Task.sleep(for: .seconds(30)); try Task.checkCancellation(); reveal = false } catch { }
        }
    }
    private enum SecretAction { case reveal, copy, copyNote, edit }
    private func authorize(_ action: SecretAction) {
        guard !authorizing, let record, store.unlocked, phase == .active, !UIScreen.main.isCaptured else { return }
        authorizing = true
        let expected = record.modified; let session = store.passSession
        accessTask = Task { @MainActor in
            defer { authorizing = false }
            do {
                try await store.authorizeSensitiveAccess()
                guard !Task.isCancelled, store.unlocked, store.passSession == session, phase != .background, !UIScreen.main.isCaptured,
                      let current = self.record, current.modified == expected else { return }
                switch action {
                case .reveal: reveal = true
                case .copy: copy(current.password)
                case .copyNote: copy(current.note)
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
        guard store.unlocked, phase == .active, !UIScreen.main.isCaptured else { return }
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

struct SIDSettingsView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Group {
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
                NavigationLink(sidText("Резервная копия и восстановление", "Backup and restore")) { PassTransferView().environmentObject(store) }
                    .frame(minHeight: 44)
                Label(sidText("Интеллект работает локально", "Intelligence runs on device"), systemImage: "wifi.slash")
                    .frame(minHeight: 44)
                WalletCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(sidText("Расширения iOS", "iOS extensions")).font(.headline)
                        Text(PassSystemExtensions.autoFillInstalled ? sidText("AutoFill: включите Spyder Pass в системных настройках паролей. Названия сайтов и логины могут появляться в системных подсказках.", "AutoFill: enable Spyder Pass in system password settings. Websites and usernames can appear in system suggestions.") : sidText("AutoFill не встроен в текущую сборку. Требуется подписанная сборка с расширениями.", "AutoFill is not embedded in this build. A signed extensions build is required."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                        Text(PassSystemExtensions.shareInstalled ? sidText("В меню «Поделиться» выберите Spyder Pass.", "Choose Spyder Pass in the system Share sheet.") : sidText("Share Extension не встроен в текущую сборку.", "Share Extension is not embedded in this build."))
                            .font(.footnote).foregroundStyle(WalletTheme.secondary)
                    }
                }
                NavigationLink { PassQuickSetupView() } label: { Label(sidText("Быстрый доступ", "Quick access"), systemImage: "hand.tap") }.frame(minHeight: 44)
                Button(sidText("Заблокировать сейф", "Lock vault")) { store.lock() }
                    .buttonStyle(SpyderActionButtonStyle())
            }.navigationTitle(sidText("Настройки", "Settings"))

        }.tint(WalletTheme.ink).privacySensitive().modifier(SIDPrivacyShield())
    }
}
