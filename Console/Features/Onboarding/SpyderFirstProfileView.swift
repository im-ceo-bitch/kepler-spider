import SwiftUI
import UIKit
import SpyderCore

/// A short finite visual transition driven by reported progress, not a timer.
struct SpyderGenesisMark: View {
    let progress: Int
    var total: Int = 6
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

/// The only editable field on the main path. Availability is established later
/// by the verified registry, never inferred from the local format check.
struct SpyderFirstProfileView: View {
    @Binding var input: String
    let linked: Bool
    let onContinue: (SpyderSetupPlan) -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var label: String? { try? IdentityNetworkOperation.label(input) }
    private var empty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hint: String {
        if label != nil {
            if !linked {
                return sidText("В этой версии имя сохранится на устройстве как черновик.", "This build saves your name as a local draft.", "Bu versiyada nomingiz qurilmada qoralama sifatida saqlanadi.")
            }
            return sidText("Доступность проверим при подключении.", "We'll check availability when connecting.", "Ulanish vaqtida nom bo‘shligini tekshiramiz.")
        }
        if !empty {
            return sidText("Имя не подходит. Используй 3–32 латинские буквы или цифры. Дефис можно ставить только внутри имени. Служебные имена недоступны.",
                           "Choose a different name. Use 3–32 Latin letters or digits, with hyphens only inside. Reserved names aren't allowed.",
                           "Boshqa nom tanlang. 3–32 ta lotin harfi yoki raqam kiriting. Defis faqat nom ichida bo‘lishi mumkin. Xizmat nomlari band.")
        }
        return sidText("От 3 до 32 латинских букв или цифр. Можно добавить дефис внутри имени.",
                       "Use 3–32 Latin letters or digits. Hyphens are allowed inside the name.",
                       "3–32 ta lotin harfi yoki raqam. Nom ichida defis ishlatish mumkin.")
    }
    private func proceed(localOnly: Bool) {
        guard let plan = try? SpyderSetupPlan.creation(input: input, localOnly: localOnly, linked: linked) else { return }
        focused = false
        onContinue(plan)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(sidText("Выбери имя", "Choose a username", "Nom tanlang"))
                .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(sidText("По этому имени тебя смогут найти в чатах после регистрации.",
                         "People can find you by this name after registration.",
                         "Ro‘yxatdan o‘tgach sizni chatlarda shu nom orqali topishadi."))
                .foregroundStyle(WalletTheme.secondary)
            VStack(alignment: .leading, spacing: 9) {
                TextField(sidText("Например, aziz", "For example, aziz", "Masalan, aziz"), text: $input)
                    .font(.title3).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .keyboardType(.asciiCapable).focused($focused)
                    .submitLabel(.continue).onSubmit { proceed(localOnly: false) }
                    .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 52)
                    .background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel(sidText("Имя пользователя", "Username", "Foydalanuvchi nomi"))
                    .accessibilityIdentifier("entry.username")
                if let label {
                    Text(verbatim: label + ".spyder").font(.headline).textSelection(.enabled)
                        .accessibilityIdentifier("entry.preview")
                }
                Text(hint).font(.subheadline)
                    .foregroundStyle(!empty && label == nil ? WalletTheme.accentText : WalletTheme.secondary)
                    .accessibilityIdentifier("entry.nameHint")
            }
            Button(sidText("Продолжить", "Continue", "Davom etish")) { proceed(localOnly: false) }
                .buttonStyle(SpyderActionButtonStyle()).disabled(label == nil)
                .accessibilityIdentifier("entry.localCreate")
            if linked {
                Button(sidText("Сначала создать ID офлайн", "Create ID offline first", "Avval oflayn ID yaratish")) {
                    proceed(localOnly: true)
                }.buttonStyle(SpyderActionButtonStyle(.tertiary))
                    .disabled(!empty && label == nil).accessibilityIdentifier("entry.offline")
            } else if empty {
                Button(sidText("Продолжить без имени", "Continue without a username", "Nomsiz davom etish")) {
                    proceed(localOnly: true)
                }.buttonStyle(SpyderActionButtonStyle(.tertiary)).accessibilityIdentifier("entry.offline")
            }
        }
        .foregroundStyle(WalletTheme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { if !voiceOver { focused = true } }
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

