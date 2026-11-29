import SwiftUI

// Local-only composer. No SpyderChatStore, HTTP, relay, or external AI.
// All results use the same authenticated record page and same encrypted store as the catalog.
struct SpyderVaultChatView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.scenePhase) private var phase
    @State private var draft = ""
    @State private var query = ""
    @State private var editor: SpyderIDRecord?
    private var results: [SpyderIDRecord] {
        guard !query.isEmpty else { return [] }
        let term = Self.searchTerm(query)
        return store.records.filter { $0.kind == .passwords && $0.passkey == nil && SpyderVaultSearch.matches(term, fields: [$0.title, $0.username, $0.website]) }
            .sorted { $0.modified > $1.modified }
    }
    static func searchTerm(_ input: String) -> String {
        SpyderVaultSearch.accountTerm(input)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label(sidText("Локальное зашифрованное хранилище", "Local encrypted storage"), systemImage: "checkmark.shield")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary).frame(maxWidth: .infinity)
                Text(sidText("Найдите аккаунт по названию или нажмите + для сохранения нового. Не вводите пароли в поле поиска.", "Find an account by name or tap + to save a new one. Do not enter passwords in search."))
                    .font(.subheadline).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
                if !query.isEmpty {
                    // Search input is not echoed into a transcript; it could accidentally contain a secret.
                    if results.isEmpty {
                        Text(sidText("Нет подходящих аккаунтов", "No matching accounts")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    }
                    ForEach(results) { item in
                        NavigationLink(value: SIDVaultRoute.record(item.id)) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(WalletTheme.accentText)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title).font(.headline)
                                        Text(item.username).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                                    }
                                    Spacer(); Image(systemName: "lock").foregroundStyle(WalletTheme.secondary)
                                }
                                Divider()
                                HStack {
                                    Text(sidText("Пароль", "Password")).font(.caption).foregroundStyle(WalletTheme.secondary)
                                    Spacer(); Text("••••••••••••"); Image(systemName: "chevron.right").font(.caption)
                                }
                            }.padding(16).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
                        }.buttonStyle(.plain).accessibilityHint(sidText("Открыть защищённую запись", "Open protected record"))
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .background(WalletTheme.canvas)
        .safeAreaInset(edge: .bottom) {
            if #available(iOS 26.0, *) { GlassEffectContainer(spacing: 10) { composer } }
            else { composer.background(.bar) }
        }
        .navigationTitle("Spyder Vault").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { SIDEditView(initial: $0).environmentObject(store) }
        .privacySensitive().modifier(SIDPrivacyShield())
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onChange(of: store.unlocked) { _, open in if !open { clear() } }
    }
    private var composer: some View {
            HStack(spacing: 10) {
                Button { editor = SpyderIDRecord(kind: .passwords) } label: {
                    Image(systemName: "plus").font(.headline).frame(width: 44, height: 44)
                }.buttonStyle(.plain).modifier(SpyderComposerGlass(interactive: true)).accessibilityLabel(sidText("Сохранить аккаунт", "Save an account"))
                TextField(sidText("Найти аккаунт…", "Find account…"), text: $draft)
                    .autocorrectionDisabled().submitLabel(.search).onSubmit(search)
                    .padding(12).modifier(SpyderComposerGlass(interactive: false))
                Button(action: search) {
                    Image(systemName: "arrow.up").font(.headline).foregroundStyle(WalletTheme.contrast)
                        .frame(width: 44, height: 44).background(WalletTheme.accent, in: Circle())
                }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(sidText("Найти", "Search"))
            }.padding(.horizontal, WalletTheme.pageInset).padding(.vertical, 8)
    }
    private func search() { query = draft.trimmingCharacters(in: .whitespacesAndNewlines); draft = "" }
    private func clear() { draft = ""; query = ""; editor = nil }
}
