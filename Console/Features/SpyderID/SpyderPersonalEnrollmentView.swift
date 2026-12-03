import SwiftUI
import SpyderCore

/// Explicitly bind one existing 24-word wallet to a local personal identity.
/// Changing the active financial account does not silently replace the personal identity.
struct SpyderPersonalEnrollmentView: View {
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var scenePhase
    @State private var certificate: PersonalDeviceCertificate?
    @State private var status = ""
    @State private var busy = false
    @State private var testOnly = false
    @State private var pairingRequest = ""
    @State private var pairingCheck = ""
    @State private var pairingOffer: PersonalPairingOffer?
    @State private var job: Task<Void, Never>?
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 20) {
            Label("Spyder ID", systemImage: "fingerprint").font(.title2.bold())
            Text("Один аккаунт для Spyder Wallet и Kelvin. Данные пока остаются локальными; сетевое восстановление ещё не подключено.").foregroundStyle(WalletTheme.secondary)
            if let certificate {
                Text("Локальная личность подтверждена").font(.headline)
                Text(certificate.identityID).font(.footnote.monospaced()).textSelection(.enabled)
                if wallet.unlocked {
                    Divider()
                    if testOnly { SpyderLegacyWalletMigrationView(identity: certificate) }
                    Divider()
                    Text("Подключить Kelvin").font(.headline)
                    Text("Создайте запрос в Kelvin. Перенесите сюда код запроса и вручную введите проверочный код, показанный в Kelvin. Сравните его на доверенном экране.").font(.footnote)
                    PersonalPairingImportView(prefix: "SPP1-REQ:") { pairingRequest = $0 }
                    TextField("SPP1-REQ:…", text: $pairingRequest, axis: .vertical).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
                        .onChange(of: pairingRequest) { _, _ in pairingCheck = ""; pairingOffer = nil }
                    TextField("Проверочный код из Kelvin", text: $pairingCheck).textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.characters)
                    Button("Подтвердить и создать ответ") { issuePairing(certificate) }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(busy || pairingRequest.isEmpty || pairingCheck.count != 16 || !testOnly)
                    if let offer = pairingOffer {
                        Text("Передайте зашифрованный ответ в Kelvin. Код действует в пределах пяти минут от создания запроса.").font(.footnote)
                        PersonalPairingCodeView(code: offer.code)
                        Text(offer.confirmationCode).font(.title3.monospaced()).textSelection(.enabled)
                        Button("Очистить ответ") { self.pairingOffer = nil; pairingRequest = ""; pairingCheck = "" }
                    }
                }
            }
            Button("Открыть существующий Spyder ID") { unlock() }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(busy)
            Toggle("Только тестовый кошелёк без реальных средств", isOn: $testOnly)
            Button("Подключить выбранный кошелёк (24 слова)") { enroll() }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || !wallet.unlocked || certificate != nil || !testOnly)
            Text("Кошелёк: " + wallet.activeAccountName).font(.footnote)
            Text("Кошельки на 12 словах остаются без изменений. Не переносите средства для подключения ID. Повторная привязка не заменяет существующую личность.").font(.footnote).foregroundStyle(WalletTheme.secondary)
            if !status.isEmpty { Text(status).font(.footnote) }
        }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity) }
        .background(WalletTheme.canvas).navigationTitle("Spyder ID").privacySensitive().modifier(SIDPrivacyShield())
        .onDisappear { reset() }.onChange(of: scenePhase) { _, value in if value == .background { reset() } }
        .onChange(of: wallet.activeWalletID) { _, _ in reset() }
        .onChange(of: wallet.unlocked) { _, value in if !value { reset() } }
    }
    private func reset() { job?.cancel(); job = nil; busy = false; testOnly = false; certificate = nil; status = ""; pairingRequest = ""; pairingCheck = ""; pairingOffer = nil }
    private func unlock() {
        guard wallet.unlocked else { return }
        let account = wallet.activeWalletID
        busy = true; status = ""
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                let value = try await Task.detached { try PersonalIdentityStore.unlock(role: .wallet) }.value
                guard !Task.isCancelled, wallet.unlocked, wallet.activeWalletID == account else { return }
                if let value {
                    let expected = try await Task.detached {
                        try SpyderSeedRecovery.withWallet(account) { try PersonalIdentity.identityID($0) }
                    }.value
                    guard !Task.isCancelled, wallet.unlocked, wallet.activeWalletID == account else { return }
                    guard value.identityID == expected else { throw PersonalIdentityError.alreadyEnrolled }
                    certificate = value
                } else { status = "На этом устройстве Spyder ID ещё не подключён." }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func issuePairing(_ bound: PersonalDeviceCertificate) {
        guard wallet.unlocked, testOnly, certificate == bound else { return }
        let account = wallet.activeWalletID
        let request = pairingRequest, check = pairingCheck.uppercased()
        busy = true; status = ""; pairingOffer = nil
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                guard try PersonalPairingIssuer.verificationCode(for: request) == check else { throw PersonalPairingError.mismatch }
                let offer = try await Task.detached {
                    try SpyderSeedRecovery.withWallet(account) { phrase in
                        try PersonalPairingIssuer.issue(requestCode: request, confirmedCode: check, phrase: phrase, expectedIdentityID: bound.identityID)
                    }
                }.value
                guard !Task.isCancelled, testOnly, wallet.unlocked, wallet.activeWalletID == account, certificate == bound, pairingRequest == request, pairingCheck.uppercased() == check else { return }
                pairingOffer = offer; status = "Ответ создан. Проверьте код на экране Kelvin."
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func enroll() {
        let account = wallet.activeWalletID
        busy = true; status = ""
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                let phrase = try await Task.detached { try SpyderSeedRecovery.withWallet(account) { try PersonalIdentity.canonicalPhrase($0) } }.value
                guard !Task.isCancelled, wallet.unlocked, wallet.activeWalletID == account else { return }
                let value = try await PersonalIdentityStore.enroll(phrase: phrase, role: .wallet)
                guard !Task.isCancelled, wallet.activeWalletID == account else { return }
                certificate = value; status = "Локальный Spyder ID подключён."
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}
