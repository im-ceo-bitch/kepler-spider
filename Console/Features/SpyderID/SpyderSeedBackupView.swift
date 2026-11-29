import SwiftUI
import UniformTypeIdentifiers

struct SpyderSeedBackupView: View {
    @EnvironmentObject private var store: SpyderIDStore
    @EnvironmentObject private var wallet: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var doc: SIDTransferDocument?
    @State private var exportIDs: [UUID] = []
    @State private var exporting = false
    @State private var importing = false
    @State private var confirm = false
    @State private var pending: Data?
    @State private var message: String?
    @State private var exportAccount: String?
    var body: some View {
        Form {
            Section("Spyder ID") {
                Label(wallet.activeAccountName, systemImage: "wallet.pass")
                Text(sidText("Копия всего локального сейфа будет доступна владельцу seed-фразы выбранного кошелька. Любой, кто знает эту фразу, сможет прочитать копию. Не используйте чужую или общую seed-фразу.", "The entire local vault backup will be accessible to the owner of the selected wallet phrase. Anyone knowing that phrase can read the backup. Do not use a shared phrase."))
                Text(sidText("Нужны и файл, и seed-фраза. Автоматическая синхронизация со Storage Nodes пока недоступна.", "Both the file and seed phrase are required. Automatic Storage Node sync is not available yet."))
            }
            Section(sidText("Экспорт", "Export")) {
                Button(sidText("Подготовить зашифрованную копию", "Prepare encrypted backup")) { confirm = true }
                    .disabled(!store.unlocked || !wallet.unlocked)
                if doc != nil {
                    Button(sidText("Сохранить файл", "Save file")) { exporting = true }
                        .disabled(!store.unlocked || exportAccount != wallet.activeWalletID)
                }
            }
            Section(sidText("Восстановление", "Restore")) {
                Text(sidText("Сначала восстановите кошелёк с той же seed-фразой. Записи из файла добавляются в текущий сейф, а не заменяют его.", "Restore the wallet with the same seed phrase first. File items are merged into the current vault, not replaced."))
                Button(sidText("Выбрать файл", "Choose file")) { importing = true }.disabled(!store.unlocked || !wallet.unlocked)
                if pending != nil {
                    Button(sidText("Восстановить с выбранным кошельком", "Restore with selected wallet")) {
                        guard let data = pending, store.unlocked, wallet.unlocked else { return }
                        do { let count = try store.seedRestore(data, walletID: wallet.activeWalletID); pending = nil; message = "\(count) " + sidText("записей прочитано", "items read") }
                        catch { message = sidText("Неверная фраза или повреждённый файл. Сейф не изменён.", "Wrong phrase or damaged file. Vault unchanged.") }
                    }
                }
            }
            if let message { Section { Text(message) } }
        }
        .navigationTitle(sidText("Seed-восстановление", "Seed recovery"))
        .confirmationDialog(sidText("Связать копию с этим кошельком?", "Bind backup to this wallet?"), isPresented: $confirm, titleVisibility: .visible) {
            Button(sidText("Подтвердить", "Confirm")) {
                guard store.unlocked, wallet.unlocked else { return }
                do {
                    let result = try store.seedBackup(walletID: wallet.activeWalletID)
                    doc = SIDTransferDocument(data: result.data); exportIDs = result.passkeyIDs; exportAccount = wallet.activeWalletID; message = nil
                } catch { message = error.localizedDescription }
            }
            Button(sidText("Отмена", "Cancel"), role: .cancel) {}
        }
        .fileExporter(isPresented: $exporting, document: doc, contentType: .data, defaultFilename: "Spyder-Vault-seed-v1.spyderid") { result in
            switch result {
            case .success:
                if store.unlocked { do { try store.markPasskeysBackedUp(exportIDs) } catch { message = error.localizedDescription; return } }
                message = sidText("Файл экспортирован. Храните резервную копию в надёжном месте.", "File exported. Keep the backup somewhere safe.")
            case .failure(let error): message = error.localizedDescription
            }
            doc = nil; exportIDs = []; exportAccount = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard store.unlocked, wallet.unlocked else { return }
            do {
                let url = try result.get(); let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                let bytes = try file.read(upToCount: 31 * 1024 * 1024 + 1) ?? Data()
                guard bytes.count <= 31 * 1024 * 1024 else { throw SpyderIDFailure.tooLarge }
                pending = bytes; message = nil
            } catch { pending = nil; message = error.localizedDescription }
        }
        .privacySensitive().modifier(SIDPrivacyShield())
        .onChange(of: wallet.activeWalletID) { _, _ in reset() }
        .onChange(of: store.unlocked) { _, open in if !open { reset() } }
        .onChange(of: phase) { _, value in if value == .background { reset() } }
    }
    private func reset() { doc = nil; pending = nil; exportIDs = []; exportAccount = nil; confirm = false; exporting = false; importing = false; message = nil }
}
