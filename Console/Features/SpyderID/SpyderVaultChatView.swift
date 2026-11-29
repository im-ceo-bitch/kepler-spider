import SwiftUI
import UIKit

// Local-only composer. No SpyderChatStore, HTTP, relay, or external AI.
struct SpyderVaultChatView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @Environment(\.scenePhase) private var phase
    @State private var query = ""
    @State private var title = ""
    @State private var username = ""
    @State private var website = ""
    @State private var password = ""
    @State private var composing = false
    @State private var message: String?
    @State private var selected: UUID?
    private var results: [SpyderIDRecord] {
        let term = Self.searchTerm(query)
        return store.records.filter { $0.kind == .passwords && $0.passkey == nil && (term.isEmpty || ($0.title + " " + $0.username + " " + $0.website).localizedCaseInsensitiveContains(term)) }
            .sorted { $0.modified > $1.modified }
    }
    static func searchTerm(_ input: String) -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["найди мой пароль от ", "найди пароль от ", "покажи пароль от ", "find my password for ", "find password for "] {
            if value.lowercased().hasPrefix(prefix) { return String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return value
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "lock.fill").font(.title2).foregroundStyle(.white)
                        .frame(width: 48, height: 48).background(WalletTheme.ink, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Spyder Vault").font(.headline)
                        Label(sidText("Локальное зашифрованное хранилище", "Local encrypted storage"), systemImage: "checkmark.shield")
                            .font(.caption).foregroundStyle(WalletTheme.secondary)
                    }
                    Spacer()
                }
                Text(sidText("Сохрани аккаунт или найди его по названию. Пароль не отправляется в обычные чаты.", "Save an account or find it by name. Passwords are never sent to ordinary chats."))
                    .font(.subheadline).padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(WalletTheme.secondary)
                    TextField(sidText("Найди пароль от Google…", "Find password for Google…"), text: $query).autocorrectionDisabled()
                }.padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                if results.isEmpty {
                    Text(sidText("Нет подходящих записей", "No matching accounts")).foregroundStyle(WalletTheme.secondary)
                }
                ForEach(results) { item in
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: "person.crop.circle").font(.title2)
                            VStack(alignment: .leading) {
                                Text(item.title).font(.headline)
                                Text(sidText("Личный аккаунт", "Personal account")).font(.caption).foregroundStyle(WalletTheme.secondary)
                            }
                            Spacer(); Image(systemName: "lock").foregroundStyle(WalletTheme.secondary)
                        }
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sidText("Логин", "Username")).font(.caption).foregroundStyle(WalletTheme.secondary)
                                Text(item.username)
                            }
                            Spacer()
                            Button { copy(item.username) } label: { Image(systemName: "doc.on.doc").frame(width: 44, height: 44) }
                                .accessibilityLabel(sidText("Копировать логин", "Copy username"))
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(sidText("Пароль", "Password")).font(.caption).foregroundStyle(WalletTheme.secondary)
                                Text(selected == item.id ? item.password : "••••••••••••")
                            }
                            Spacer()
                            Button { selected = selected == item.id ? nil : item.id } label: {
                                Image(systemName: selected == item.id ? "eye.slash" : "eye").frame(width: 44, height: 44)
                            }.accessibilityLabel(sidText("Показать или скрыть пароль", "Show or hide password"))
                            Button { copy(item.password) } label: { Image(systemName: "doc.on.doc").frame(width: 44, height: 44) }
                                .accessibilityLabel(sidText("Копировать пароль", "Copy password"))
                        }
                        Divider()
                        Label(sidText("Зашифровано на устройстве", "Encrypted on device"), systemImage: "checkmark.shield")
                            .font(.caption).foregroundStyle(.green)
                    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WalletTheme.divider))
                }
                if let message { Text(message).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .background(WalletTheme.canvas)
        .safeAreaInset(edge: .bottom) {
            Button { message = nil; composing = true } label: {
                Label(sidText("Сохранить аккаунт", "Save an account"), systemImage: "plus.circle")
            }.buttonStyle(SpyderActionButtonStyle()).padding(16).background(WalletTheme.canvas)
        }
        .navigationTitle("Spyder Vault").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $composing, onDismiss: clearDraft) {
            NavigationStack {
                Form {
                    Section(sidText("Новый аккаунт", "New account")) {
                        TextField(sidText("Сервис (например Google)", "Service (e.g. Google)"), text: $title)
                        TextField(sidText("Сайт (необязательно)", "Website (optional)"), text: $website).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField(sidText("Почта или логин", "Email or username"), text: $username).autocorrectionDisabled().textInputAutocapitalization(.never)
                        SecureField(sidText("Пароль", "Password"), text: $password).autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    if let message { Text(message).font(.footnote) }
                    Button(sidText("Зашифровать и сохранить", "Encrypt and save"), action: save)
                        .disabled(!store.unlocked || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || username.isEmpty || password.isEmpty)
                }.navigationTitle("Spyder Vault").toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(sidText("Отмена", "Cancel")) { composing = false; clearDraft() } }
                }
            }.privacySensitive().modifier(SIDPrivacyShield())
        }
        .privacySensitive().modifier(SIDPrivacyShield())
        .onChange(of: phase) { _, value in if value == .background { selected = nil; composing = false; clearDraft(); query = ""; message = nil } }
        .onChange(of: store.unlocked) { _, open in if !open { selected = nil; composing = false; clearDraft(); query = ""; message = nil } }
        .onDisappear { selected = nil; clearDraft() }
    }
    private func clearDraft() { title = ""; username = ""; password = ""; website = "" }
    private func save() {
        guard store.unlocked else { return }
        var record = SpyderIDRecord(kind: .passwords)
        record.title = title; record.username = username; record.password = password; record.website = website
        do { try store.save(record); clearDraft(); composing = false; query = ""; message = sidText("Аккаунт сохранён", "Account saved") }
        catch { message = error.localizedDescription }
    }
    private func copy(_ value: String) {
        guard store.unlocked else { return }
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(30)])
        message = sidText("Скопировано на 30 секунд", "Copied for 30 seconds")
    }
}
