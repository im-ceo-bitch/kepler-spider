#if SPYDER_MESSENGER_V2
import SwiftUI
import UIKit
import SpyderCore

/// Root profile is local-first. It reads the existing authorized session and the
/// in-process native provider projection; it makes NO network requests on a tab switch.
@MainActor struct SpyderIdentityPlatformHome: View {
    @EnvironmentObject private var access: WalletAccess
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.scenePhase) private var phase
    @AppStorage("spyder.wallet.language") private var language = SpiderGenesisPolicy.systemLanguage
    @AppStorage(SpiderGenesisPolicy.pendingKey) private var pendingAccount = ""
    @AppStorage(SpiderGenesisPolicy.deferredKey) private var deferredAccount = ""
    @State private var loadedTicket: SpyderIdentitySessionTicket?
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var avatar: UIImage?
    @State private var profileError = false
    @State private var photoError = false
    @State private var recoveredWords = false

    private var ticket: SpyderIdentitySessionTicket? { access.identityTicket }
    private var boundSession: Bool {
        guard let loadedTicket else { return false }
        return access.isCurrentIdentity(loadedTicket, active: true)
    }
    private var certifiedName: String? {
        guard pendingAccount.isEmpty, SpyderIdentityProfilePolicy.canPresentNetworkName(candidate: chat.usesCandidateEvents && SpyderMessengerCandidateRegistry.provider is SpyderNativeWalletBackend,
              ready: chat.candidateReady && chat.isCandidateReady(for: ticket), active: phase == .active, localIdentity: ticket?.identityID,
              providerIdentity: chat.activePersonaID),
              let label = try? IdentityNetworkOperation.label(chat.myUsername),
              chat.myUsername == label + ".spyder" else { return nil }
        return chat.myUsername
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if boundSession {
                    profileCard
                    if let ticket, SpiderGenesisPolicy.destination(pending: pendingAccount, deferred: deferredAccount, authorizedAccount: ticket.rootAccountID) == .localHome {
                        WalletCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Label(sidText("Локальный Spider ID", "Local Spider ID", "Mahalliy Spider ID"), systemImage: "clock").font(.headline)
                                Text(sidText("Регистрация не завершена. Локальные данные остаются на этом устройстве; чаты и публикация будут доступны после настройки сети.", "Registration is incomplete. Local data stays on this device; chats and publishing require network setup.", "Ro‘yxatdan o‘tish yakunlanmagan. Mahalliy ma’lumotlar qurilmada qoladi; chat va e’lon uchun tarmoq sozlanishi kerak."))
                                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                                Button(sidText("Продолжить регистрацию", "Continue registration", "Ro‘yxatdan o‘tishni davom ettirish")) {
                                    guard access.isCurrentIdentity(ticket, active: phase == .active), pendingAccount == ticket.rootAccountID else { return }
                                    deferredAccount = ""
                                }.buttonStyle(SpyderActionButtonStyle(.secondary))
                            }
                        }
                    }
                    WalletCard {
                        NavigationLink { SpyderSpacesHome() } label: {
                            SpyderIdentityRow(symbol: "rectangle.on.rectangle",
                                title: "Spyder Spaces",
                                detail: sidText("Личные и бизнес-пространства · Studio", "Personal and business spaces · Studio", "Shaxsiy va biznes makonlari · Studiya"))
                        }.buttonStyle(.plain)
                    }
                    WalletCard {
                        NavigationLink { SpyderCardsHome() } label: {
                            SpyderIdentityRow(symbol: "person.crop.rectangle",title: "Spyder Card",
                                detail: sidText("Дизайн визитки и печать", "Card design and print", "Vizitka dizayni va bosma"))
                        }.buttonStyle(.plain)
                    }
                    if let loadedTicket {
                        WalletCard {
                            NavigationLink { SpyderSignatureHome(ticket:loadedTicket) } label: {
                                SpyderIdentityRow(symbol:"signature",title:"Spyder Signature",
                                    detail:sidText("Подпись документов · Проверка","Document signing · Verification","Hujjat imzosi · Tekshirish"))
                            }.buttonStyle(.plain)
                        }
                    }
                    securityCard
                } else {
                    WalletCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Label(sidText("Локальный ID недоступен", "Local ID unavailable", "Mahalliy ID mavjud emas"), systemImage: "person.crop.circle.badge.exclamationmark")
                                .font(.title3.bold())
                            Text(sidText("Проверь существующую привязку ID. Новая личность не будет создана автоматически.", "Check the existing ID binding. A new identity will not be created automatically.", "Mavjud ID bog‘lanishini tekshiring. Yangi identifikator avtomatik yaratilmaydi."))
                                .foregroundStyle(WalletTheme.secondary).font(.subheadline)
                            NavigationLink { SpyderIdentityDevicesPage() } label: {
                                Text(sidText("Проверить ID", "Check ID", "ID ni tekshirish")).spyderPrimaryButton()
                            }.buttonStyle(.plain)
                        }
                    }
                }
                WalletCard {
                    VStack(spacing: 0) {
                        NavigationLink { SpyderIdentityDevicesPage() } label: {
                            SpyderIdentityRow(symbol: "iphone.and.arrow.forward",
                                title: sidText("Доверенные устройства", "Trusted devices", "Ishonchli qurilmalar"),
                                detail: sidText("Состояние реестра и управление", "Registry and device management", "Reyestr va qurilmalarni boshqarish"))
                        }.buttonStyle(.plain)
                        Divider()
                        NavigationLink { SpyderIdentitySecurityPage() } label: {
                            SpyderIdentityRow(symbol: "lock.shield", title: sidText("Безопасность", "Security", "Xavfsizlik"),
                                detail: sidText("Вход и восстановление", "Sign-in and recovery", "Kirish va tiklash"))
                        }.buttonStyle(.plain)
                        Divider()
                        NavigationLink { SpyderIdentitySettingsPage() } label: {
                            SpyderIdentityRow(symbol: "gearshape", title: sidText("Настройки", "Settings", "Sozlamalar"),
                                detail: sidText("Оформление, язык и уведомления", "Appearance, language and notifications", "Ko‘rinish, til va bildirishnomalar"))
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { SpyderRootHeader(title: "Spyder ID") }
            ToolbarItem(placement: .topBarTrailing) { SpyderRootMark() }
        }
        .onAppear { load() }
        .onChange(of: access.identitySessionEpoch) { _, _ in clear(); if phase == .active { load() } }
        .onChange(of: access.identityBinding) { _, _ in load() }
        .onChange(of: access.unlocked) { _, value in if !value { clear() } else { load() } }
        .onChange(of: phase) { _, next in if next == .background { clear() } else if next == .active { load() } }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
    }

    private var profileCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Label("Spyder ID", systemImage: "person.crop.rectangle").font(.subheadline.weight(.semibold))
                Spacer()
                Text(sidText("Тестовая сеть", "Test network", "Sinov tarmog‘i")).font(.caption)
                    .foregroundStyle(WalletTheme.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) { portrait; profileTitle }
                VStack(alignment: .leading, spacing: 14) { portrait; profileTitle }
            }
            if !profile.bio.isEmpty {
                Text(profile.bio).font(.body).foregroundStyle(WalletTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if profileError || photoError {
                Label(sidText("Не удалось прочитать часть локального профиля.", "Part of the local profile could not be read.", "Mahalliy profilning bir qismini o‘qib bo‘lmadi."), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            NavigationLink { SpiderLocalProfileSettings(onSaved: load) } label: {
                Label(sidText("Редактировать профиль", "Edit profile", "Profilni tahrirlash"), systemImage: "pencil")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .background(WalletTheme.canvas, in: Capsule())
                    .overlay(Capsule().strokeBorder(WalletTheme.divider, lineWidth: 1))
                    .contentShape(Capsule())
            }.buttonStyle(.plain)
            Text(sidText("Фото, имя и описание сохранены на устройстве. Публикация профиля — отдельная функция.", "Photo, name and bio are local. Profile publishing is a separate feature.", "Rasm, ism va tavsif qurilmada saqlanadi. Profilni e’lon qilish alohida funksiya."))
                .font(.footnote).foregroundStyle(WalletTheme.secondary)
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 34, style: .continuous))
    }
    private var portrait: some View {
        Group {
            if let avatar { Image(uiImage: avatar).resizable().scaledToFill() }
            else { Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(WalletTheme.secondary).padding(8) }
        }.frame(width: 84, height: 84).background(WalletTheme.canvas).clipShape(Circle()).accessibilityHidden(true)
    }
    private var profileTitle: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(profile.name.isEmpty ? sidText("Твой профиль", "Your profile", "Profilingiz") : profile.name)
                .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            if let certifiedName {
                Text(certifiedName).font(.headline).textSelection(.enabled)
                Label(sidText("Имя проверено при запуске сети", "Name verified at network startup", "Nom tarmoq ishga tushganda tekshirilgan"), systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(WalletTheme.secondary)
            } else {
                Label(sidText("Имя сети не подтверждено в текущем сеансе", "Network name not verified in this session", "Tarmoq nomi joriy seansda tasdiqlanmagan"), systemImage: "clock")
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
            }
        }
    }
    private var securityCard: some View {
        WalletCard {
            VStack(alignment: .leading, spacing: 12) {
                Label(sidText("Восстановление ID", "ID recovery", "ID ni tiklash"), systemImage: "key.horizontal")
                    .font(.headline)
                Text(recoveredWords
                    ? sidText("Проверка записи 24 слов выполнена. Реальное восстановление проверяется отдельно.", "Recovery words were checked. Actual recovery is tested separately.", "24 so‘zning yozilishi tekshirilgan. Haqiqiy tiklash alohida sinovdan o‘tkaziladi.")
                    : sidText("Сохрани фразу восстановления, чтобы не потерять доступ к ID.", "Save your recovery phrase to avoid losing access to your ID.", "ID ga kirishni yo‘qotmaslik uchun tiklash iborasini saqlang."))
                    .font(.subheadline).foregroundStyle(WalletTheme.secondary)
                NavigationLink { SpiderRecoveryPhraseView() } label: {
                    Text(recoveredWords ? sidText("Управлять восстановлением", "Manage recovery", "Tiklashni boshqarish") : sidText("Настроить восстановление", "Set up recovery", "Tiklashni sozlash"))
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(WalletTheme.accentText)
            }
        }
    }
    private func clear() {
        loadedTicket = nil; profile = .init(); avatar = nil
        profileError = false; photoError = false; recoveredWords = false
    }
    private func load() {
        guard phase == .active, let ticket, access.isCurrentIdentity(ticket, active: true) else { clear(); return }
        var nextProfile = SpiderGenesisPolicy.Profile()
        var nextAvatar: UIImage?
        var nextProfileError = false
        var nextPhotoError = false
        do { nextProfile = try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID) }
        catch { nextProfileError = true }
        do {
            let raw = try SpyderIdentityAvatarStore.read(identity: ticket.identityID)
            nextAvatar = SpyderIdentityAvatarStore.image(raw)
            nextPhotoError = raw != nil && nextAvatar == nil
        } catch { nextPhotoError = true }
        profile = nextProfile; avatar = nextAvatar
        profileError = nextProfileError; photoError = nextPhotoError
        recoveredWords = UserDefaults.standard.bool(forKey: SpiderGenesisPolicy.recoveryKey(account: ticket.rootAccountID))
        loadedTicket = ticket
    }
}

struct SpyderIdentityRow: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 46, height: 46)
                .background(WalletTheme.canvas, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                if let detail { Text(detail).font(.caption).foregroundStyle(WalletTheme.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                .foregroundStyle(WalletTheme.secondary).accessibilityHidden(true)
        }.padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}
#endif
