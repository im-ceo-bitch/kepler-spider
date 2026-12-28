import SwiftUI
import PhotosUI
import UIKit
import SpyderCore

/// A short finite visual transition driven by reported progress, not a timer.
struct SpyderGenesisMark: View {
    let progress: Int
    var total: Int = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let unit = min(size.width, size.height) / 2
                for ring in 0..<4 {
                    let radius = unit * CGFloat(0.43 + Double(ring) * 0.165)
                    let count = 12 + ring * 7
                    let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    context.stroke(Path(ellipseIn: rect), with: .color(WalletTheme.accent.opacity(0.15)), lineWidth: 1)
                    for index in 0..<count {
                        let angle = Double(index) / Double(count) * 2 * Double.pi + Double(ring) * 0.35
                        let x = center.x + CGFloat(cos(angle)) * radius
                        let y = center.y + CGFloat(sin(angle)) * radius
                        let dot: CGFloat = (index + ring).isMultiple(of: 4) ? 2 : 1.35
                        let point = CGRect(x: x-dot, y: y-dot, width: dot*2, height: dot*2)
                        context.fill(Path(ellipseIn: point), with: .color(WalletTheme.accent.opacity(0.36 + Double((index+ring)%4)*0.13)))
                    }
                }
            }.frame(width: 156, height: 156)
            Image("SpyderLaunchLogo").renderingMode(.template).resizable().scaledToFit()
                .frame(width: 48, height: 48).foregroundStyle(WalletTheme.accent)
            Circle().trim(from: 0, to: CGFloat(min(max(progress, 0), max(1, total))) / CGFloat(max(1, total)))
                .stroke(WalletTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90)).frame(width: 164, height: 164)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: progress)
        }.frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}

struct SpyderGenesisStages: View {
    let keyReady: Bool
    let identityReady: Bool
    let profileReady: Bool
    let spaceReady: Bool
    let working: Bool
    private enum StageState: Equatable {
        case done, pending, working, draft, deferred
        var symbol: String {
            switch self {
            case .done: return "checkmark.circle.fill"
            case .pending: return "circle"
            case .working: return "circle.dotted"
            case .draft: return "pencil.circle"
            case .deferred: return "clock"
            }
        }
        var title: String {
            switch self {
            case .done: return sidText("Готово", "Ready", "Tayyor")
            case .pending: return sidText("Ожидает", "Pending", "Kutilmoqda")
            case .working: return sidText("Настройка", "Setting up", "Sozlanmoqda")
            case .draft: return sidText("Черновик", "Draft", "Qoralama")
            case .deferred: return sidText("Позже", "Later", "Keyinroq")
            }
        }
    }
    private var stages: [(String, StageState)] {
        [
            (sidText("Защищённый ключ", "Protected key", "Himoyalangan kalit"), keyReady ? .done : .pending),
            (sidText("Локальная идентичность", "Local identity", "Mahalliy ID"), identityReady ? .done : working ? .working : .pending),
            (sidText("Блокчейн-регистрация", "Blockchain registration", "Blokcheyn ro‘yxati"), .deferred),
            (sidText("Доверенное устройство в сети", "Trusted network device", "Tarmoqdagi ishonchli qurilma"), .deferred),
            (sidText("Имя и профиль", "Name and profile", "Ism va profil"), profileReady ? .draft : .pending),
            (sidText("Personal Space", "Personal Space", "Shaxsiy makon"), spaceReady ? .draft : .pending),
            (sidText("Защищённая связь", "Secure communication", "Himoyalangan aloqa"), .deferred)
        ]
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(stages.indices, id: \.self) { index in
                let stage = stages[index]
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: stage.1.symbol)
                        .foregroundStyle(stage.1 == .done ? Color.green : WalletTheme.secondary)
                        .frame(width: 22).accessibilityHidden(true)
                    Text(stage.0).font(.subheadline)
                    Spacer(minLength: 6)
                    Text(stage.1.title).font(.caption.weight(.medium)).foregroundStyle(WalletTheme.secondary)
                }.accessibilityElement(children: .combine)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius, style: .continuous))
    }
}

/// Reuses the existing profile, avatar and local Spaces stores. No remote
/// publication, automatic account linking, key migration or network requests.
@MainActor struct SpyderFirstProfileView: View {
    let binding: SpyderPersonalBinding
    let epoch: UUID
    let createPersonalDraft: Bool
    let onComplete: () -> Void
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var draft = SpiderGenesisPolicy.Profile()
    @State private var baseline = SpiderGenesisPolicy.Profile()
    @State private var loaded = false
    @State private var photo: PhotosPickerItem?
    @State private var oldPhoto: Data?
    @State private var newPhoto: Data?
    @State private var avatar: UIImage?
    @State private var avatarReadable = false
    @State private var photoBusy = false
    @State private var saving = false
    @State private var profileReady = false
    @State private var spaceReady = false
    @State private var wantsSpace = true
    @State private var notice = ""

    private var current: Bool {
        phase == .active && access.unlocked && access.hasWallet && access.finishingSetup &&
        access.identitySessionEpoch == epoch && access.identityBinding == binding &&
        (try? SpyderPersonalBinding.read()) == binding &&
        access.accounts.contains(where: { $0.id == binding.accountID })
    }
    private var validName: Bool {
        draft.domain.isEmpty || (try? IdentityNetworkOperation.label(draft.domain)) != nil
    }
    private var validLength: Bool {
        draft.name.count <= SpyderIdentityProfilePolicy.maxName && draft.bio.count <= SpyderIdentityProfilePolicy.maxBio
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(sidText("Твоё пространство", "Your space", "Shaxsiy makoning")).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("Настрой профиль. Пока он хранится на устройстве, имя не закреплено в сети.", "Set up your profile. It stays on this device; the name is not reserved on the network.", "Profilni sozlang. Hozircha qurilmada saqlanadi; ism tarmoqda band qilinmagan."))
                .foregroundStyle(WalletTheme.secondary)
            if loaded {
                PhotosPicker(selection: $photo, matching: .images) {
                    VStack(spacing: 8) {
                        if let avatar {
                            Image(uiImage: avatar).resizable().scaledToFill().frame(width: 84, height: 84).clipShape(Circle())
                        } else {
                            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 54))
                                .frame(width: 84, height: 84).background(WalletTheme.surface, in: Circle())
                        }
                        Text(sidText("Фото профиля", "Profile photo", "Profil rasmi")).font(.subheadline.weight(.medium))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.plain).disabled(!avatarReadable || photoBusy || saving)
                if photoBusy { ProgressView() }
                VStack(alignment: .leading, spacing: 8) {
                    Text(sidText("Имя", "Name", "Ism")).font(.headline)
                    TextField(sidText("Твоё имя", "Your name", "Isming"), text: $draft.name)
                        .textContentType(.name).padding(14)
                        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    Text(sidText("Имя пользователя", "Username", "Foydalanuvchi ismi")).font(.headline)
                    HStack {
                        TextField(sidText("Например, aziz", "For example, aziz", "Masalan, aziz"), text: $draft.domain)
                            .accessibilityLabel(sidText("Имя пользователя", "Username", "Foydalanuvchi ismi"))
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                        Text(verbatim: ".spyder").foregroundStyle(WalletTheme.secondary)
                    }.padding(14).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    Text(validName
                         ? sidText("Локальный черновик имени · доступность не проверена", "Local name draft · availability not checked", "Mahalliy ism qoralamasi · mavjudligi tekshirilmagan")
                         : sidText("3–32 латинских символа, цифры или дефис внутри имени", "Use 3–32 Latin letters, digits or an internal hyphen", "3–32 lotin harfi, raqam yoki ichki chiziqcha"))
                        .font(.caption).foregroundStyle(validName ? WalletTheme.secondary : Color.red)
                    TextField(sidText("О себе (необязательно)", "About (optional)", "O‘zim haqimda (ixtiyoriy)"), text: $draft.bio, axis: .vertical)
                        .lineLimit(2...4).padding(14)
                        .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    if !validLength {
                        Label(sidText("Сократи имя до 40 символов и описание до 160.", "Use at most 40 characters for your name and 160 for your bio.", "Ism 40, tavsif 160 belgidan oshmasin."), systemImage: "exclamationmark.circle")
                            .font(.footnote).foregroundStyle(WalletTheme.accentText)
                    }
                }.disabled(saving)
                if !spaceReady {
                    Toggle(sidText("Создать личное пространство (черновик)", "Create a personal space (draft)", "Shaxsiy makon yaratish (qoralama)"), isOn: $wantsSpace)
                        .tint(WalletTheme.accent)
                    Text(sidText("Ничего не публикуется автоматически.", "Nothing is published automatically.", "Hech narsa avtomatik e’lon qilinmaydi."))
                        .font(.footnote).foregroundStyle(WalletTheme.secondary)
                }
                if access.finishingSetup {
                    Toggle(sidText("Блокировка приложения", "App lock", "Ilova qulfi"),
                           isOn: Binding(get: { access.appLockEnabled }, set: { access.setAppLockEnabled($0) }))
                        .tint(WalletTheme.accent)
                    SpyderGenesisStages(keyReady: true, identityReady: true, profileReady: profileReady, spaceReady: spaceReady, working: saving)
                }
                Button(sidText("Сохранить черновик", "Save draft", "Qoralamani saqlash")) {
                    save(finish: false)
                }.buttonStyle(SpyderActionButtonStyle(.secondary)).disabled(!current || !validName || !validLength || photoBusy || saving)
                Button(access.finishingSetup
                       ? sidText("Продолжить в Spyder", "Continue to Spyder", "Spyderga davom etish")
                       : sidText("Готово", "Done", "Tayyor")) {
                    save(finish: true)
                }.buttonStyle(SpyderActionButtonStyle()).disabled(!current || !validName || !validLength || photoBusy || saving)
                Text(sidText("Настрой восстановление позже в разделе безопасности. Без резервного способа потеря устройства может означать потерю ключа.", "Set up recovery later in Security. Without backup, losing your device may mean losing your key.", "Tiklashni keyin xavfsizlik bo‘limida sozlang. Zaxira bo‘lmasa qurilma bilan kalit ham yo‘qolishi mumkin."))
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            } else {
                Button(sidText("Повторить загрузку", "Retry loading", "Qayta yuklash")) { load() }
                    .buttonStyle(SpyderActionButtonStyle(.secondary))
                if access.finishingSetup {
                    Button(sidText("Продолжить без изменения профиля", "Continue without changing profile", "Profilni o‘zgartirmasdan davom etish")) {
                        guard current else { return }; onComplete()
                    }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                }
            }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary).accessibilityAddTraits(.updatesFrequently) }
        }
        .foregroundStyle(WalletTheme.ink)
        .onAppear { wantsSpace = createPersonalDraft; load() }
        .task(id: phase == .active ? photo : nil) {
            guard current, avatarReadable, let item = photo else { return }
            photoBusy = true
            defer { if photo == item { photoBusy = false } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      current, photo == item, !Task.isCancelled else { return }
                let prepared = try await SpyderIdentityAvatarStore.preparePhoto(data)
                guard current, photo == item, !Task.isCancelled else { return }
                newPhoto = prepared
                avatar = SpyderIdentityAvatarStore.image(prepared)
            } catch {
                guard current, photo == item, !Task.isCancelled else { return }
                notice = sidText("Не удалось загрузить фото.", "Could not load photo.", "Rasm yuklanmadi.")
            }
        }
        .onChange(of: access.identitySessionEpoch) { _, _ in clearSensitiveDraft() }
        .onChange(of: phase) { _, next in
            if next == .background { clearSensitiveDraft() }
            else if next == .active && current && !loaded { load() }
        }
        .onChange(of: access.unlocked) { _, unlocked in if !unlocked { clearSensitiveDraft() } }
        .onDisappear { clearSensitiveDraft() }
        .privacySensitive().modifier(SIDPrivacyShield())
        .overlay { if phase != .active { WalletTheme.canvas.ignoresSafeArea() } }
    }
    private func clearSensitiveDraft() {
        loaded = false; photo = nil; oldPhoto = nil; newPhoto = nil; avatar = nil
        draft = .init(); baseline = .init(); avatarReadable = false; photoBusy = false
        profileReady = false; spaceReady = false; notice = ""
    }
    private func load() {
        guard current, !loaded else { return }
        do {
            draft = try SpyderIdentityProfilePolicy.read(account: binding.accountID); baseline = draft
            profileReady = !draft.name.isEmpty || !draft.domain.isEmpty || !draft.bio.isEmpty
            loaded = true; notice = ""
        } catch {
            notice = sidText("Профиль не прочитан. Старые данные не перезаписаны.", "Profile could not be read. Existing data was not overwritten.", "Profil o‘qilmadi. Eski ma’lumotlar ustidan yozilmadi.")
            return
        }
        do {
            oldPhoto = try SpyderIdentityAvatarStore.read(identity: binding.identityID)
            newPhoto = oldPhoto; avatar = SpyderIdentityAvatarStore.image(oldPhoto); avatarReadable = true
        } catch { avatarReadable = false }
        do {
            let spaces = try SpyderSpaceLocalStore(identity: binding.identityID).list()
            spaceReady = spaces.contains { !$0.archived && $0.draft.content.kind != .business }
            if spaces.contains(where: { $0.slug == "personal" || $0.draft.content.kind != .business }) {
                wantsSpace = false // no duplicate or implicit restoration of archived spaces
            }
        } catch { wantsSpace = false }
    }
    private func save(finish: Bool) {
        guard current, loaded, validName, validLength, !saving, !photoBusy else { return }
        saving = true; defer { saving = false }
        notice = ""
        do {
            draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.domain.isEmpty { draft.domain = try IdentityNetworkOperation.label(draft.domain) }
            baseline = try SpyderIdentityProfilePolicy.saveGenesis(account: binding.accountID, expected: baseline, draft: draft)
            profileReady = true
            if avatarReadable, newPhoto != oldPhoto {
                try SpyderIdentityAvatarStore.save(identity: binding.identityID, expected: oldPhoto, replacement: newPhoto)
                oldPhoto = newPhoto
            }
            if wantsSpace && !spaceReady {
                let store = try SpyderSpaceLocalStore(identity: binding.identityID)
                let existing = try store.list()
                if !existing.contains(where: { $0.slug == "personal" || $0.draft.content.kind != .business }) {
                    let name = draft.name.isEmpty ? sidText("Личное пространство", "Personal space", "Shaxsiy makon") : draft.name
                    _ = try store.create(slug: "personal", content: .init(title: name, template: .pure, kind: .personal))
                }
                spaceReady = try store.list().contains { !$0.archived && $0.draft.content.kind != .business }
                wantsSpace = false
            }
            notice = sidText("Черновик сохранён на устройстве.", "Draft saved on this device.", "Qoralama qurilmada saqlandi.")
            if finish, current { onComplete() }
        } catch {
            // Profile, avatar and space are separate atomic stores. Preserve any
            // successful earlier commit and compare baselines again on retry.
            notice = sidText("Не всё удалось сохранить. Уже сохранённые данные не удалены. Проверь поля или отключи создание пространства и повтори.", "Not everything could be saved. Saved data was kept. Check the fields or turn off space creation and retry.", "Hammasi saqlanmadi. Saqlangan ma’lumotlar o‘chirilmadi. Maydonlarni tekshiring yoki makon yaratishni o‘chirib qayta urining.")
        }
    }
}

/// The lightweight build also exposes the same saved profile. It never
/// asserts the Messenger runtime or remote publishing capabilities.
@MainActor struct SpyderLocalProfileSummary: View {
    let ticket: SpyderIdentitySessionTicket
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.scenePhase) private var phase
    @State private var profile = SpiderGenesisPolicy.Profile()
    @State private var avatar: UIImage?
    @State private var spaces: [SpyderSpacePolicy.Local] = []
    @State private var loaded = false
    private var current: Bool { access.isCurrentIdentity(ticket, active: phase == .active) }

    var body: some View {
        WalletCard {
            VStack(alignment: .leading, spacing: 14) {
                if current, loaded {
                    HStack(spacing: 14) {
                        if let avatar {
                            Image(uiImage: avatar).resizable().scaledToFill().frame(width: 60, height: 60).clipShape(Circle())
                        } else {
                            Image(systemName: "person.crop.circle").font(.system(size: 44))
                                .frame(width: 60, height: 60).foregroundStyle(WalletTheme.secondary)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(profile.name.isEmpty ? "Spyder ID" : profile.name).font(.title2.bold())
                            if !profile.domain.isEmpty, let label = try? IdentityNetworkOperation.label(profile.domain) {
                                Text(label + ".spyder").font(.subheadline)
                                Text(sidText("Черновик имени", "Name draft", "Ism qoralamasi")).font(.caption).foregroundStyle(WalletTheme.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if !profile.bio.isEmpty { Text(profile.bio).font(.subheadline) }
                    if !spaces.isEmpty {
                        Divider()
                        ForEach(spaces) { space in
                            Label(space.draft.content.title, systemImage: "rectangle.on.rectangle")
                            Text(sidText("Локальный черновик", "Local draft", "Mahalliy qoralama"))
                                .font(.caption).foregroundStyle(WalletTheme.secondary)
                        }
                    }
                    NavigationLink {
                        SpiderLocalProfileSettings(onSaved: reload)
                    } label: {
                        Label(sidText("Редактировать профиль", "Edit profile", "Profilni tahrirlash"), systemImage: "pencil")
                    }.buttonStyle(SpyderActionButtonStyle(.secondary))
                } else {
                    Text(sidText("Локальный профиль недоступен", "Local profile unavailable", "Mahalliy profil mavjud emas")).foregroundStyle(WalletTheme.secondary)
                    Button(sidText("Повторить", "Retry", "Qayta urinish")) { reload() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: phase) { _, next in if next == .active { reload() } else { clear() } }
        .onChange(of: access.identitySessionEpoch) { _, _ in clear() }
        .privacySensitive().modifier(SIDPrivacyShield())
    }
    private func clear() { profile = .init(); avatar = nil; spaces = []; loaded = false }
    private func reload() {
        guard current else { clear(); return }
        do {
            profile = try SpyderIdentityProfilePolicy.read(account: ticket.rootAccountID)
            avatar = SpyderIdentityAvatarStore.image(try? SpyderIdentityAvatarStore.read(identity: ticket.identityID))
            spaces = (try? SpyderSpaceLocalStore(identity: ticket.identityID).list().filter { !$0.archived }) ?? []
            loaded = true
        } catch { clear() }
    }
}

