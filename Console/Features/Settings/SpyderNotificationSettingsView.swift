import SwiftUI
import UserNotifications

private enum SpyderAlertTone: String, CaseIterable, Identifiable {
    case pulse, system, mute
    var id: String { rawValue }
    var label: String {
        switch self {
        case .pulse: "Spyder Pulse"
        case .system: "Системный звук"
        case .mute: "Без звука"
        }
    }
}

/// The APNs path is diagnosed in three separate layers; 'queued' is NOT proof of delivery.
struct SpyderNotificationSettingsView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @AppStorage("spyder.chat.sound.preference") private var tone = "pulse"
    @AppStorage("spyder.chat.sound.sent.enabled") private var sendingSound = true
    @State private var permission = "Проверяем…"
    @State private var checking = false


    var body: some View {
        List {
            Section {
                Toggle(chat.usesCandidateEvents ? sidText("Разрешить уведомления", "Allow notifications") : sidText("Сообщения и приглашения", "Messages and invitations"), isOn: Binding(
                    get: { chat.pushEnabled },
                    set: { enabled in Task {
                        if enabled { await chat.enablePush() } else { await chat.disablePush() }
                        await reloadDiagnostics()
                    }})).disabled(!chat.hasIdentity)
            } header: { Text("Чаты") } footer: {
                Text(chat.usesCandidateEvents ? sidText("Текст переписки не передаётся в APNs. Для доставки пока требуется отдельная регистрация маршрута у оператора независимого шлюза.", "Message content is not sent to APNs. Delivery still requires separate route enrollment by the independent gateway operator.") : sidText("Push мессенджера не содержит текст сообщения.", "Push notifications do not contain message text."))
            }
            Section("Звуки") {
                if !chat.usesCandidateEvents {
                Picker("Звук входящих", selection: $tone) {
                    ForEach(SpyderAlertTone.allCases) { option in Text(option.label).tag(option.rawValue) }
                }
                .onChange(of: tone) { _, selected in Task { await chat.updatePushSound(selected) } }
                Button { SpyderSonicPlayer.shared.preview("spyder_receive") } label: { Label("Прослушать Spyder Pulse", systemImage: "play.circle") }
                } else {
                    Text(sidText("Пилотный шлюз использует системный звук. Его можно отключить в настройках iOS.", "The pilot gateway uses the system sound. You can disable it in iOS Settings.")).font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Звук отправки сообщения", isOn: $sendingSound)
                Button { SpyderSonicPlayer.shared.preview("spyder_sent") } label: { Label("Прослушать звук отправки", systemImage: "play.circle") }
            }
            Section("Диагностика доставки") {
                LabeledContent("Разрешение iOS", value: permission)
                if chat.usesCandidateEvents {
                    LabeledContent(sidText("Токен APNs", "APNs token"), value: chat.candidateAPNsTokenReady ? sidText("Получен", "Received") : sidText("Не получен", "Not received"))
                    LabeledContent(sidText("Подписка шлюза", "Gateway enrollment"), value: sidText("Не подтверждена", "Not confirmed"))
                } else {
                LabeledContent("Messenger → APNs", value: chat.pushProviderReady.map { $0 ? "Настроено" : "Не настроено" } ?? "Не проверено")
                LabeledContent("Подписка чатов", value: chat.pushRegisteredOnServer.map { $0 ? "Зарегистрирована" : "Нет" } ?? "Не проверена")
                if let serverTone = chat.pushSoundOnServer { LabeledContent("Звук на сервере", value: SpyderAlertTone(rawValue: serverTone)?.label ?? serverTone) }
                if let status = chat.lastAPNsResponse { LabeledContent("Последний ответ Apple", value: status == 200 ? "200 · принято APNs" : "HTTP \(status)") }
                if let attempted = chat.lastAPNsAttempt { Text("Последняя попытка: " + attempted).font(.caption).foregroundStyle(.secondary) }
                }
                if let pushStatus = chat.pushStatus { Text(pushStatus).font(.footnote).foregroundStyle(.secondary) }
                Button(checking ? "Проверяем…" : "Проверить подключение") { Task { await reloadDiagnostics() } }.disabled(checking)
                if !chat.usesCandidateEvents { Button("Отправить тестовое уведомление чата") { Task { await chat.sendTestPush() } }.disabled(!chat.pushEnabled || chat.pushRegisteredOnServer != true) }
            }
            Section { Text("Принятие запроса APNs не гарантирует появление баннера. Показ и звук зависят от настроек iOS и Фокусирования.").font(.footnote).foregroundStyle(.secondary) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Уведомления и звуки")
        .navigationBarTitleDisplayMode(.large)
        .task { await reloadDiagnostics() }
    }

    private func reloadDiagnostics() async {
        guard !checking else { return }
        checking = true
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized: permission = "Разрешено"
        case .provisional: permission = "Тихие уведомления"
        case .denied: permission = "Запрещено — открой настройки iPhone"
        case .notDetermined: permission = "Не запрошено"
        case .ephemeral: permission = "Временное"
        @unknown default: permission = "Неизвестно"
        }
        if chat.usesCandidateEvents { await chat.resumeCandidatePushRegistration() }
        await chat.refreshPushDiagnostics()
        checking = false
    }
}
