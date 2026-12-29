import SwiftUI

/// Local statistics and real existing export routes. Unimplemented providers are not switches.
struct SpyderPassDataView: View {
    @EnvironmentObject private var store: SpyderIDStore
    private var assets: [SpyderIDRecord] { store.records.filter { $0.fileData != nil } }
    private var assetBytes: Int64 { assets.reduce(0) { $0 + Int64($1.fileData?.count ?? 0) } }
    var body: some View {
        SIDPage {
            if store.authorizedVault {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "externaldrive.fill").font(.largeTitle).foregroundStyle(WalletTheme.accentText)
                    Text(sidText("На этом устройстве", "On this device", "Shu qurilmada")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading) {
                            Text("\(store.records.count)").font(.title.bold()).monospacedDigit()
                            Text(sidText("Записи", "Records", "Yozuvlar")).font(.caption)
                        }
                        Spacer(minLength: 0)
                        VStack(alignment: .leading) {
                            Text("\(assets.count)").font(.title.bold()).monospacedDigit()
                            Text(sidText("Вложения", "Attachments", "Biriktirmalar")).font(.caption)
                        }
                    }
                    Text(ByteCountFormatter.string(fromByteCount: assetBytes, countStyle: .file) + " · " + sidText("оригиналы файлов", "original files", "asl fayllar")).font(.footnote)
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(WalletTheme.onInk)
                    .background(WalletTheme.ink, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
                Text(sidText("Хранилища", "Storage", "Saqlash")).font(.title2.bold())
                status("iphone", sidText("На устройстве", "On device", "Qurilmada"), sidText("Локальное шифрование", "Local encryption", "Mahalliy shifrlash"))
                if PassCloudAvailability.enabled {
                    NavigationLink(value: SIDVaultRoute.cloud) {
                        HStack {
                            status("icloud", "iCloud Sync", store.passAutoStatus ?? sidText("Настройки и состояние", "Settings and status", "Sozlamalar va holat"))
                            Image(systemName: "chevron.forward").accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } else {
                    LabeledContent("iCloud Sync", value: sidText("Временно отключено", "Temporarily disabled", "Vaqtincha o‘chirilgan"))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                NavigationLink(value: SIDVaultRoute.drive) { HStack { status("externaldrive", "Vault Drive", sidText("История и копии изменений", "History and incremental backups", "Tarix va o‘zgarishlar nusxalari")); Image(systemName: "chevron.right") } }.buttonStyle(.plain)
                Text(sidText("Управление", "Manage", "Boshqaruv")).font(.title2.bold())
                NavigationLink(value: SIDVaultRoute.backup) {
                    HStack { Label(sidText("Экспорт и импорт", "Export and import", "Eksport va import"), systemImage: "arrow.up.arrow.down"); Spacer(); Image(systemName: "chevron.right") }
                }.buttonStyle(SpyderActionButtonStyle(.secondary))
                NavigationLink(value: SIDVaultRoute.security) {
                    HStack { Label(sidText("Безопасность и восстановление", "Security and recovery", "Xavfsizlik va tiklash"), systemImage: "shield"); Spacer(); Image(systemName: "chevron.right") }
                }.buttonStyle(SpyderActionButtonStyle(.secondary))
                NavigationLink { PassMigrationView().environmentObject(store) } label: { HStack { Label(sidText("Смена устройства", "Change device", "Qurilmani almashtirish"), systemImage: "iphone.and.arrow.forward"); Spacer(); Image(systemName: "chevron.right") } }.buttonStyle(SpyderActionButtonStyle(.secondary))
                Text(sidText("Храни ключ восстановления отдельно от файла резервной копии.", "Keep your recovery key separate from the backup file.", "Tiklash kalitini zaxira nusxa faylidan alohida saqlang.")).font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
        }.navigationTitle(sidText("Данные и резервные копии", "Data and backups", "Ma’lumotlar va zaxira nusxalar")).navigationBarTitleDisplayMode(.inline)
            .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func status(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(WalletTheme.accentText).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) { Text(title).font(.headline); Text(detail).font(.subheadline).foregroundStyle(WalletTheme.secondary) }
            Spacer(minLength: 0)
        }.frame(minHeight: 52)
    }
}
