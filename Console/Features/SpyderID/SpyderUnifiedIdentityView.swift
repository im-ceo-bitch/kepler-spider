import SwiftUI

struct SpyderUnifiedIdentityView: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var identity: String?
    @State private var nickname = ""
    @State private var status: String?
    @State private var vault = false
    @State private var auth = false
    @State private var connected = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    Image(systemName: "fingerprint").font(.largeTitle).foregroundStyle(WalletTheme.contrast)
                        .frame(width: 64, height: 64).background(WalletTheme.ink, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Spyder ID").font(.title2.bold())
                        Text(identity == nil ? sidText("Не открыт", "Not unlocked") : (nickname.isEmpty ? wallet.activeAccountName : "@" + nickname)).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                    }
                    Spacer()
                    if identity != nil { Image(systemName: "checkmark.shield").foregroundStyle(.green).font(.title2) }
                }.padding(16).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WalletTheme.divider))
                if let identity {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(sidText("Криптографический ID", "Cryptographic ID")).font(.headline)
                            Text(identity).font(.footnote.monospaced()).textSelection(.enabled)
                            Divider()
                            TextField(sidText("Локальное имя", "Local username"), text: $nickname).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(sidText("Сохранить локальное имя", "Save local username")) {
                                let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard value.range(of: "^[A-Za-z0-9_]{3,32}$", options: .regularExpression) != nil else { status = sidText("3–32 латинских символа, цифры или _", "3–32 letters, digits or _"); return }
                                UserDefaults.standard.set(value, forKey: "spyder.identity.localname.v1." + identity); nickname = value
                                status = sidText("Имя сохранено на устройстве. Не зарегистрировано глобально.", "Name saved on device. Not globally registered.")
                            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                            Text(sidText("Публичная регистрация имени и синхронизация профиля появятся после запуска сети.", "Public username registration and profile sync require the network.")).font(.caption).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                } else {
                    Button { unlock() } label: { Label(sidText("Открыть Spyder ID", "Unlock Spyder ID"), systemImage: "faceid") }
                        .buttonStyle(SpyderActionButtonStyle()).disabled(!wallet.unlocked)
                }
                VStack(spacing: 0) {
                    row("Wallet", detail: wallet.activeAccountName, symbol: "wallet.pass")
                    Divider()
                    Button { vault = true } label: { row("Private Vault", detail: sidText("Локальный сейф", "Local vault"), symbol: "lock", chevron: true) }.buttonStyle(.plain)
                    Divider()
                    Button { auth = true } label: { row("Sign in with Spyder", detail: sidText("Предпросмотр · сеть не подключена", "Preview · network unavailable"), symbol: "fingerprint", chevron: true) }.buttonStyle(.plain)
                    Divider()
                    Button { connected = true } label: { row("Connected Accounts", detail: sidText("Необязательно", "Optional"), symbol: "link", chevron: true) }.buttonStyle(.plain)
                    Divider()
                    row("Private Storage", detail: sidText("Узлы пока недоступны", "Nodes not available yet"), symbol: "externaldrive")
                }.padding(.horizontal, 14).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WalletTheme.divider))
                Text(sidText("Spyder ID восстанавливается из seed-фразы выбранного кошелька. Существующие профили переписки пока независимы. Сейф остаётся общим локальным хранилищем; привязка резервной копии добровольна.", "Spyder ID is derived from the selected wallet phrase. Existing chat identities remain independent. The local vault remains shared; binding a backup is optional."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let status { Text(status).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }.padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).navigationTitle("Spyder ID").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $vault) { SpyderIDVisualPreview() }
        .sheet(isPresented: $auth) { SpyderAuthPreviewView(nickname: nickname) }
        .sheet(isPresented: $connected) { SpyderConnectedAccountsView() }
        .onChange(of: wallet.activeWalletID) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func row(_ name: String, detail: String, symbol: String, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) { Text(name).font(.headline); Text(detail).font(.caption).foregroundStyle(WalletTheme.secondary) }
            Spacer(); if chevron { Image(systemName: "chevron.right").font(.caption).foregroundStyle(WalletTheme.secondary) }
        }.padding(.vertical, 12).frame(minHeight: 52).contentShape(Rectangle())
    }
    private func unlock() {
        guard wallet.unlocked else { return }
        do {
            let id = try SpyderSeedRecovery.withWallet(wallet.activeWalletID) { try SpyderSeedRecovery.identity($0) }
            identity = id; nickname = UserDefaults.standard.string(forKey: "spyder.identity.localname.v1." + id) ?? ""; status = nil
        } catch { status = sidText("Не удалось открыть ID. Повторите авторизацию.", "Could not unlock ID. Authenticate again.") }
    }
    private func reset() { identity = nil; nickname = ""; status = nil; vault = false; auth = false; connected = false }
}

private struct SpyderAuthPreviewView: View {
    let nickname: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    Text("auth.spyder.ac · Preview").font(.caption).foregroundStyle(WalletTheme.secondary)
                    Text("Sign in with Spyder").font(.title.bold())
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 64))
                    Text(nickname.isEmpty ? "Spyder Identity" : "@" + nickname).font(.title2.bold())
                    Divider()
                    VStack(alignment: .leading, spacing: 16) {
                        Text(sidText("Пример запрашиваемых данных", "Example requested data")).font(.headline)
                        Label(sidText("Публичное имя", "Public name"), systemImage: "checkmark.circle")
                        Label(sidText("Идентификатор для приложения", "App-specific identifier"), systemImage: "checkmark.circle")
                        Label(sidText("Кошелёк и сейф не передаются", "Wallet and vault are not shared"), systemImage: "shield")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button {} label: { Label("Continue with Face ID", systemImage: "faceid") }.buttonStyle(SpyderActionButtonStyle()).disabled(true)
                    Text(sidText("Это предпросмотр. Сервер авторизации и SDK ещё не развёрнуты.", "This is a preview. The authorization server and SDK are not deployed." )).font(.footnote).foregroundStyle(WalletTheme.secondary)
                    Text("Your identity belongs to you.").font(.caption).foregroundStyle(WalletTheme.secondary)
                }.padding(24).frame(maxWidth: 480).frame(maxWidth: .infinity)
            }.toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { dismiss() } } }
        }.tint(WalletTheme.ink)
    }
}
private struct SpyderConnectedAccountsView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Connected Accounts").font(.largeTitle.bold())
                    Text(sidText("Почта не нужна для Spyder ID. Подключение внешних аккаунтов пока не реализовано.", "Email is not required for Spyder ID. External account connection is not implemented yet.")).foregroundStyle(WalletTheme.secondary)
                    ForEach(["Google", "Apple", "Microsoft"], id: \.self) { name in
                        HStack {
                            Image(systemName: "envelope").font(.title2).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 4) { Text(name).font(.headline); Text("Not connected").font(.caption).foregroundStyle(WalletTheme.secondary) }
                            Spacer(); Image(systemName: "plus.circle").foregroundStyle(WalletTheme.secondary)
                        }.accessibilityElement(children: .combine)
                        Divider()
                    }
                }.padding(20)
            }.toolbar { ToolbarItem(placement: .cancellationAction) { Button(sidText("Закрыть", "Close")) { dismiss() } } }
        }.tint(WalletTheme.ink)
    }
}
