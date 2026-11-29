import SwiftUI

/// Wallet-derived identity, separate from existing messaging credentials.
struct SpyderUnifiedIdentityView: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var identity: String?
    @State private var nickname = ""
    @State private var status: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 12) {
                    Image(systemName: "fingerprint").font(.largeTitle).foregroundStyle(WalletTheme.contrast)
                        .frame(width: 72, height: 72).background(WalletTheme.accent, in: Circle())
                    Text(wallet.activeAccountName).font(.title2.weight(.semibold))
                    Text(sidText("Криптографическая личность", "Cryptographic identity")).font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
                if let identity {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(sidText("Криптографический ID", "Cryptographic ID")).font(.headline)
                            Text(identity).font(.footnote.monospaced()).textSelection(.enabled)
                            Divider()
                            TextField(sidText("Локальная метка", "Local label"), text: $nickname).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button(sidText("Сохранить метку", "Save label")) {
                                let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard value.range(of: "^[A-Za-z0-9_]{3,32}$", options: .regularExpression) != nil else { status = sidText("3–32 латинских символа, цифры или _", "3–32 letters, digits or _"); return }
                                UserDefaults.standard.set(value, forKey: "spyder.identity.localname.v1." + identity); nickname = value
                                status = sidText("Метка сохранена только на устройстве.", "Label saved on this device only.")
                            }.buttonStyle(SpyderActionButtonStyle(.secondary))
                        }
                    }
                } else {
                    Button { unlock() } label: { Label(sidText("Показать ID", "Show ID"), systemImage: "faceid") }
                        .buttonStyle(SpyderActionButtonStyle()).disabled(!wallet.unlocked)
                }
                Text(sidText("ID восстанавливается из seed-фразы выбранного кошелька. Публичное имя в чатах пока принадлежит отдельной личности. Локальная метка не является глобальным username.", "The ID derives from the selected wallet recovery phrase. The public chat name currently belongs to a separate identity. The local label is not a global username."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let status { Text(status).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).navigationTitle(sidText("ID кошелька", "Wallet identity")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: wallet.activeWalletID) { _, _ in reset() }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
        .onDisappear { reset() }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func unlock() {
        guard wallet.unlocked else { return }
        do {
            let id = try SpyderSeedRecovery.withWallet(wallet.activeWalletID) { try SpyderSeedRecovery.identity($0) }
            identity = id; nickname = UserDefaults.standard.string(forKey: "spyder.identity.localname.v1." + id) ?? ""; status = nil
        } catch { status = sidText("Не удалось открыть ID. Повторите авторизацию.", "Could not unlock ID. Authenticate again.") }
    }
    private func reset() { identity = nil; nickname = ""; status = nil }
}

struct SpyderAuthPreviewView: View {
    let nickname: String
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text(sidText("Предпросмотр · сервер не подключён", "Preview · server not connected")).font(.caption).foregroundStyle(WalletTheme.secondary)
                Image(systemName: "fingerprint").font(.largeTitle).foregroundStyle(WalletTheme.contrast)
                    .frame(width: 72, height: 72).background(WalletTheme.accent, in: Circle())
                Text("Sign in with Spyder").font(.title.weight(.semibold))
                Text(nickname.isEmpty ? "Spyder Identity" : "@" + nickname).font(.headline)
                WalletCard {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(sidText("Пример запрашиваемых данных", "Example requested data")).font(.headline)
                        Label(sidText("Публичное имя", "Public name"), systemImage: "checkmark.circle")
                        Label(sidText("Идентификатор для приложения", "App-specific identifier"), systemImage: "checkmark.circle")
                        Label(sidText("Кошелёк и сейф не передаются", "Wallet and vault are not shared"), systemImage: "shield")
                    }
                }
                Text(sidText("Сервер авторизации и SDK ещё не развёрнуты. Вход в стороннее приложение недоступен.", "The authorization server and SDK are not deployed. Third-party sign-in is unavailable.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
            }.padding(WalletTheme.pageInset).frame(maxWidth: 480).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).navigationTitle("Sign in with Spyder").navigationBarTitleDisplayMode(.inline)
    }
}

struct SpyderConnectedAccountsView: View {
    var body: some View {
        List {
            Section {
                ForEach(["Google", "Apple", "Microsoft"], id: \.self) { name in
                    HStack {
                        Image(systemName: "envelope").frame(width: 30)
                        Text(name)
                        Spacer(); Text(sidText("Не подключено", "Not connected")).font(.caption).foregroundStyle(WalletTheme.secondary)
                    }.accessibilityElement(children: .combine)
                }
            } footer: {
                Text(sidText("Почта не обязательна. Подключение внешних аккаунтов ещё не реализовано.", "Email is optional. External account connection is not implemented yet."))
            }
        }.navigationTitle(sidText("Подключённые аккаунты", "Connected accounts")).navigationBarTitleDisplayMode(.inline)
    }
}

struct SpyderStorageStatusView: View {
    var onOpenVault: (() -> Void)? = nil
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 52)).foregroundStyle(WalletTheme.accentText)
                    .padding(.top, 16).accessibilityHidden(true)
                Text("Private Storage").font(.title2.weight(.semibold))
                Text(sidText("Сеть хранения ещё не запущена", "Storage network is not live yet")).foregroundStyle(WalletTheme.secondary)
                WalletCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Label(sidText("Локальное зашифрованное хранилище", "Local encrypted vault"), systemImage: "iphone")
                        Divider()
                        Label(sidText("Сетевые копии недоступны", "Network backups unavailable"), systemImage: "wifi.slash")
                        Divider()
                        Label(sidText("Резервная копия через файл", "File-based backup"), systemImage: "doc.zipper")
                    }
                }
                Text(sidText("Для восстановления нужны экспортированный файл и соответствующий ключ или seed-фраза. Автоматическая синхронизация пока недоступна.", "Recovery requires the exported file and its matching key or recovery phrase. Automatic sync is not available.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
                if let onOpenVault {
                    Button(sidText("Открыть Vault", "Open Vault"), action: onOpenVault).buttonStyle(SpyderActionButtonStyle())
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).navigationTitle("Spyder Storage").navigationBarTitleDisplayMode(.inline)
    }
}
