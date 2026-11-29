import SwiftUI
import CoreImage.CIFilterBuiltins

/// Canonical identity navigation. Messaging credentials remain independent of wallet keys.
struct SpyderIdentityHubView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingViewer = false
    private let onOpenVault: (() -> Void)?
    private let onOpenCards: (() -> Void)?
    init(onOpenVault: (() -> Void)? = nil, onOpenCards: (() -> Void)? = nil) {
        self.onOpenVault = onOpenVault; self.onOpenCards = onOpenCards
    }
    @AppStorage(SpyderMotionKeys.enabled) private var motionEnabled = true


    var body: some View {
        WalletSettingsView(identitySections: AnyView(identitySections), onOpenCards: onOpenCards)
        .fullScreenCover(isPresented: $showingViewer) { SpyderIdentityViewer() }
        .onChange(of: chat.activePersonaID) { _, _ in showingViewer = false }
        .task {
            if chat.hasIdentity {
                await chat.refresh()
                await chat.loadInviteSettings()
            }
        }
        .alert("Spyder ID", isPresented: Binding(
            get: { chat.errorMessage != nil }, set: { if !$0 { chat.errorMessage = nil } }
        )) { Button("Понятно", role: .cancel) { chat.errorMessage = nil } }
            message: { Text(chat.errorMessage ?? "") }
    }

    private var identitySections: some View {
        Group {
            Section {
                identityHeader
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if chat.hasIdentity && !chat.inviteCode.isEmpty {
                    shareActions.listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else if !chat.hasIdentity { noIdentityHint }
            }.listRowBackground(Color.clear)
            Section {
                profileGroup
            } header: { Text("Учётная запись") } footer: {
                Text(sidText("Профиль переписки и криптографический ID кошелька пока имеют независимые ключи.", "Messaging profile and cryptographic wallet ID currently use independent keys."))
            }.listRowBackground(WalletTheme.surface)
            Section("Сервисы Spyder") { servicesGroup }.listRowBackground(WalletTheme.surface)
            Section("Общение и приватность") { preferencesGroup }.listRowBackground(WalletTheme.surface)
        }
    }

    private var identityHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image("SpyderBrandText").resizable().renderingMode(.template).scaledToFit().frame(width: 88, height: 26).accessibilityLabel("Spyder")
                Spacer()
                Text("DIGITAL ID").font(.caption2.weight(.medium)).tracking(1.5).foregroundStyle(.white.opacity(0.75))
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 18) { avatarButton; identityDetails }
                VStack(alignment: .leading, spacing: 14) { avatarButton; identityDetails }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .foregroundStyle(.white)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: WalletTheme.cornerRadius))
    }

    private var avatarButton: some View {
        NavigationLink { SpyderPersonaStyleView() } label: {
            SpyderProfileAvatarView(motion: chat.myAvatar?.motion ?? .pulse,
                accent: chat.myAvatar?.color ?? .blue, diameter: 108,
                animate: motionEnabled && !reduceMotion, seed: chat.myAvatar?.seed ?? "",
                cornerRadius: 54, ringStyle: chat.personaStyle.ring)
        }.buttonStyle(.plain).disabled(!chat.hasIdentity)
            .accessibilityLabel("Настроить аватар")
    }

    private var identityDetails: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(chat.hasIdentity ? (chat.myName.isEmpty ? "Spyder ID" : chat.myName) : "Твой Spyder ID")
                .font(.largeTitle.bold())
            Text(chat.myUsername.isEmpty ? "Только по приглашению" : "@" + chat.myUsername)
                .font(.headline).foregroundStyle(Color.white.opacity(0.78)).textSelection(.enabled)
            if chat.hasIdentity {
                Label(chat.personaPrivacy.title, systemImage: chat.personaPrivacy.symbol)
                    .font(.caption.weight(.medium)).foregroundStyle(Color.white.opacity(0.78))
                if !chat.myBio.isEmpty { Text(chat.myBio).font(.subheadline) }
                if !chat.myStatus.isEmpty { Text(chat.myStatus).font(.caption).foregroundStyle(Color.white.opacity(0.78)) }
                Label(chat.connected ? "Сеть доступна" : "Соединение восстанавливается",
                      systemImage: chat.connected ? "checkmark.shield" : "wifi.slash")
                    .font(.footnote).foregroundStyle(Color.white.opacity(0.78))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shareActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { shareQR; shareInvite }
            VStack(spacing: 8) { shareQR; shareInvite }
        }
    }

    private var shareQR: some View {
            NavigationLink { SpyderIdentityQRView() } label: {
                Label("Мой QR", systemImage: "qrcode")
                    .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity).frame(minHeight: 48)
            }
            .buttonStyle(SpyderActionButtonStyle(.primary))
    }

    private var shareInvite: some View {
            ShareLink(item: SpyderInviteLink.url(code: chat.inviteCode)?.absoluteString ?? chat.inviteCode) {
                Label("Поделиться", systemImage: "square.and.arrow.up")
                    .fixedSize(horizontal: true, vertical: false).frame(maxWidth: .infinity).frame(minHeight: 48)
            }
            .buttonStyle(SpyderActionButtonStyle(.secondary))
    }

    private var noIdentityHint: some View {
        WalletCard {
            Text(sidText("Создайте профиль во вкладке «Чаты», чтобы получать приглашения и выбрать публичное имя.", "Create a profile in Chats to receive invitations and choose a public name."))
                .font(.subheadline).foregroundStyle(WalletTheme.secondary)
        }
    }

    private var profileGroup: some View {
        Group {
            NavigationLink { SpyderProfileEditView() } label: { Label("Личные данные", systemImage: "person.crop.circle") }.disabled(!chat.hasIdentity)
            NavigationLink { SpyderPersonaStyleView() } label: { Label("Аватар", systemImage: "paintpalette") }.disabled(!chat.hasIdentity)
            NavigationLink { SpyderPersonasView() } label: { Label("Мои личности", systemImage: "person.2.crop.square.stack") }
            
            Button { showingViewer = true } label: { Label("Карточка личности", systemImage: "person.text.rectangle") }.disabled(!chat.hasIdentity)
            NavigationLink { SpyderIdentityPrivacyView() } label: { Label("Приватность", systemImage: "eye.slash") }.disabled(!chat.hasIdentity)
        }
    }

    private var servicesGroup: some View {
        Group {
            NavigationLink { SpyderAuthPreviewView(nickname: chat.myUsername) } label: { Label("Sign in with Spyder · Preview", systemImage: "fingerprint") }
            NavigationLink { SpyderStorageStatusView(onOpenVault: onOpenVault) } label: { Label("Spyder Storage", systemImage: "externaldrive") }
            NavigationLink { SpyderConnectedAccountsView() } label: { Label("Подключённые аккаунты", systemImage: "link") }
        }
    }

    private var preferencesGroup: some View {
        Group {
            NavigationLink { SpyderNotificationSettingsView() } label: { Label("Уведомления и звуки", systemImage: "bell.badge") }
            NavigationLink { SpyderChatConnectionSettingsView() } label: { Label("Сеть и диагностика", systemImage: "network") }
        }
    }

}

private struct SpyderIdentityPrivacyView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @State private var savingPrivacy = false
    @State private var savingInvites = false
    private var accent: Color { WalletTheme.accentText }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: chat.personaPrivacy.symbol).font(.system(size: 48, weight: .light))
                    Text("Твоя приватность").font(.title2.bold())
                    Text("Кто может найти тебя и начать общение").font(.subheadline).foregroundStyle(WalletTheme.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 16)
                Text("Приватность и приглашения").font(.headline)
                Toggle(isOn: Binding(
                    get: { chat.limitUnknownContacts },
                    set: { enabled in
                        savingInvites = true
                        Task {
                            await chat.setLimitUnknownContacts(enabled)
                            savingInvites = false
                        }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Только по приглашению").font(.subheadline.weight(.medium))
                        Text("Новые контакты подключаются по коду, ссылке или QR.")
                            .font(.caption)
                            .foregroundStyle(WalletTheme.secondary)
                    }
                }
                .tint(WalletTheme.ink)
                .disabled(!chat.hasIdentity || savingInvites || savingPrivacy)
                if savingInvites { ProgressView("Сохраняем настройку…") }
                Divider()
                Text("Видимость профиля")
                    .font(.subheadline.weight(.semibold))
                ForEach(SpyderPersonaPrivacy.allCases) { mode in
                    Button {
                        savingPrivacy = true
                        Task { _ = await chat.setPersonaPrivacy(mode); savingPrivacy = false }
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: mode.symbol).frame(width: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode.title).font(.subheadline.bold())
                                Text(mode.explanation).font(.caption).foregroundStyle(WalletTheme.secondary)
                            }
                            Spacer(minLength: 0)
                            if chat.personaPrivacy == mode { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent) }
                        }.foregroundStyle(WalletTheme.ink).padding(12)
                            .frame(minHeight: 60)
                    }
                    .buttonStyle(SpyderChoiceButtonStyle(selected: chat.personaPrivacy == mode))
                    .disabled(!chat.hasIdentity || savingPrivacy || savingInvites)
                    .accessibilityAddTraits(chat.personaPrivacy == mode ? .isSelected : [])
                }
                if savingPrivacy { ProgressView() }
                Text("Для Public нужен @username. Hidden не удаляет старые чаты и не делает личность анонимной перед сервером. Личности, созданные приватными, по-прежнему не передают APNs-токен.")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary)
            }
            .padding(WalletTheme.pageInset)
        }
            .background(WalletTheme.canvas)
            .navigationTitle(sidText("Приватность", "Privacy"))
            .task { if chat.hasIdentity { await chat.loadInviteSettings() } }
            .alert("Spyder ID", isPresented: Binding(get: { chat.errorMessage != nil }, set: { if !$0 { chat.errorMessage = nil } })) {
                Button(sidText("Закрыть", "Close")) { chat.errorMessage = nil }
            } message: { Text(chat.errorMessage ?? "") }
    }
}

private struct SpyderProfileEditView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var displayName = ""
    @State private var username = ""
    @State private var bio = ""
    @State private var status = ""
    @AppStorage(SpyderMotionKeys.avatar) private var avatarValue = SpyderAvatarMotion.pulse.rawValue
    @AppStorage(SpyderMotionKeys.accent) private var accentValue = SpyderSignalAccent.red.rawValue
    @State private var saving = false
    @State private var result: String?

    var body: some View {
        Form {
                Section {
                    VStack(spacing: 10) {
                        SpyderProfileAvatarView(motion: chat.myAvatar?.motion ?? .pulse, accent: chat.myAvatar?.color ?? .blue, diameter: 104, animate: false, seed: chat.myAvatar?.seed ?? "", ringStyle: chat.personaStyle.ring)
                        Text(displayName.isEmpty ? "Spyder ID" : displayName).font(.title2.bold())
                        if !username.isEmpty { Text("@" + username).font(.subheadline).foregroundStyle(WalletTheme.secondary) }
                        NavigationLink("Настроить аватар") { SpyderPersonaStyleView() }
                    }.frame(maxWidth: .infinity).padding(.vertical, 12)
                }.listRowBackground(WalletTheme.surface)
                Section("Имя") {
                    TextField("Имя профиля", text: $displayName)
                        .textContentType(.nickname)
                        .autocorrectionDisabled()
                    Button("Сохранить имя") {
                        Task {
                            saving = true
                            let ok = await chat.updateDisplayName(displayName)
                            saving = false
                            result = ok ? "Имя обновлено" : "Не удалось обновить имя"
                        }
                    }
                    .disabled(saving || !chat.hasIdentity || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.listRowBackground(WalletTheme.surface)
                Section("О себе") {
                    TextField("Биография (до 160 символов)", text: $bio, axis: .vertical)
                        .lineLimit(2...5)
                    TextField("Статус (до 64 символов)", text: $status)
                    Button("Сохранить профиль и аватар") {
                        Task {
                            saving = true
                            let ok = await chat.updateProfile(bio: bio, status: status,
                                motion: chat.myAvatar?.motion ?? .pulse,
                                accent: chat.myAvatar?.color ?? .blue)
                            saving = false
                            result = ok ? "Профиль сохранён" : "Не удалось обновить профиль"
                        }
                    }
                    .disabled(saving || !chat.hasIdentity || bio.count > 160 || status.count > 64)
                    Text("Параметры анимированного аватара передаются контактам; видео или фотография не загружаются.")
                        .font(.footnote)
                }.listRowBackground(WalletTheme.surface)
                Section("Username") {
                    TextField("username", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Сохранить @username") {
                        Task {
                            saving = true
                            let ok = await chat.claimUsername(username)
                            saving = false
                            result = ok ? "Username сохранён" : "Не удалось сохранить username"
                        }
                    }
                    .disabled(saving || !chat.hasIdentity || username.count < 3)
                    Text("@username уникален во всей сети. Видимость определяется уровнем Public / Private / Hidden. Допустимы 3–20 символов: латинские буквы, цифры и _. Отдельный кошелёк не создаётся.")
                        .font(.footnote)
                }.listRowBackground(WalletTheme.surface)
                if let result { Text(result).font(.footnote) }
            }
            .scrollContentBackground(.hidden)
            .background(WalletTheme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("Личные данные")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
            .onAppear {
                displayName = chat.myName
                username = chat.myUsername
                bio = chat.myBio
                status = chat.myStatus
            }
    }
}

struct SpyderIdentityQRView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.dismiss) private var dismiss
    private var qrValue: String { SpyderInviteLink.url(code: chat.inviteCode)?.absoluteString ?? "" }

    var body: some View {
        VStack(spacing: 20) {
                Text("Мой Spyder QR").font(.title2.bold())
                if let image = qrCode(qrValue) {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable().scaledToFit()
                        .frame(width: 220, height: 220)
                        .padding(17).background(Color.white, in: RoundedRectangle(cornerRadius: 24))
                        .accessibilityLabel("QR-код профиля")
                }
                Text(qrValue).font(.headline.monospaced()).textSelection(.enabled)
                ShareLink(item: qrValue) { Label("Поделиться", systemImage: "square.and.arrow.up") }
                Text("QR содержит код подключения этой личности. Отправляй его тем, с кем хочешь общаться. Hidden блокирует новые подключения даже по QR. Ключи и адреса кошелька не передаются.")
                    .font(.footnote).foregroundStyle(WalletTheme.secondary).multilineTextAlignment(.center)
            }
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WalletTheme.canvas.ignoresSafeArea())
            .navigationTitle("Мой QR")
    }

    private func qrCode(_ value: String) -> UIImage? {
        guard !value.isEmpty else { return nil }
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(value.utf8)
        generator.correctionLevel = "M"
        let context = CIContext()
        guard let output = generator.outputImage,
              let cg = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

