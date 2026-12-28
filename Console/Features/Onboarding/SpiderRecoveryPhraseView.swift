import SwiftUI
import LocalAuthentication
import UIKit

/// Deliberate, authenticated backup of the already-bound root identity. Never
/// copies, exports, logs, or synchronizes the recovery phrase automatically.
@MainActor struct SpiderRecoveryPhraseView: View {
    @EnvironmentObject private var access: WalletAccess
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var words: [String] = []
    @State private var challenge: RecoveryChallenge?
    @State private var answers = ["", "", ""]
    @State private var verifying = false
    @State private var busy = false
    @State private var notice = ""
    @State private var context: LAContext?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var confirmed = false
    @State private var revealedTicket: SpyderIdentitySessionTicket?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Label(sidText("Восстановление Spider ID", "Spider ID recovery"), systemImage: "key.horizontal").font(.title2.bold())
                Text(sidText("Запиши 24 слова офлайн. Никому их не отправляй. Без них или доступного доверенного устройства восстановление может оказаться невозможным. История сообщений восстанавливается отдельно.", "Write down 24 words offline. Never share them. Without them or an available trusted device, recovery may be impossible. Message history is restored separately.")).foregroundStyle(WalletTheme.secondary)
                if confirmed {
                    Label(sidText("Слова проверены", "Words verified"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(sidText("Это подтверждение записи слов, а не тест восстановления на другом устройстве.", "This confirms the word check, not a recovery test on another device.")).font(.footnote)
                }
                if busy { ProgressView() }
                if words.isEmpty {
                    Button(sidText("Показать 24 слова", "Reveal 24 words")) { reveal() }.buttonStyle(SpyderActionButtonStyle()).disabled(busy || access.identityTicket == nil)
                } else if verifying, let challenge {
                    Text(sidText("Проверь три слова", "Verify three words")).font(.headline)
                    ForEach(challenge.positions.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(sidText("Слово №\(challenge.positions[index]+1)", "Word #\(challenge.positions[index]+1)", "\(challenge.positions[index]+1)-so‘z")).font(.headline)
                            ForEach(challenge.choices[index], id: \.self) { word in
                                Button { answers[index] = word } label: {
                                    HStack { Text(word); Spacer(); if answers[index] == word { Image(systemName: "checkmark.circle.fill") } }.padding(12).frame(minHeight: 44).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain).accessibilityAddTraits(answers[index] == word ? .isSelected : [])
                            }
                        }
                    }
                    Button(sidText("Подтвердить сохранение", "Confirm backup")) {
                        guard challenge.verifies(answers, words: words), let ticket = revealedTicket, access.isCurrentIdentity(ticket, active: phase == .active) else { clear(); return }
                        UserDefaults.standard.set(true, forKey: SpiderGenesisPolicy.recoveryKey(account: ticket.rootAccountID)); confirmed = true; clear()
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }.buttonStyle(SpyderActionButtonStyle()).disabled(!challenge.verifies(answers, words: words))
                    Button(sidText("Показать слова снова", "Show words again")) { verifying = false; answers = ["", "", ""] }.buttonStyle(SpyderActionButtonStyle(.secondary))
                } else {
                    LazyVGrid(columns: typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 132))], spacing: 10) {
                        ForEach(words.indices, id: \.self) { index in
                            Text("\(index+1). \(words[index])").font(.body.monospaced()).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(WalletTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }.privacySensitive()
                    Button(sidText("Я записал слова", "I wrote down the words")) { verifying = true }.buttonStyle(SpyderActionButtonStyle())
                    Button(sidText("Скрыть", "Hide")) { clear() }.buttonStyle(SpyderActionButtonStyle(.secondary))
                }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(WalletTheme.secondary) }
            }.padding(WalletTheme.pageInset).frame(maxWidth: 540).frame(maxWidth: .infinity)
        }.background(WalletTheme.canvas).foregroundStyle(WalletTheme.ink).privacySensitive()
        .navigationTitle(sidText("Восстановление", "Recovery")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(sidText("Готово", "Done")) { clear(); dismiss() } } }
        .onAppear { if let ticket = access.identityTicket { confirmed = UserDefaults.standard.bool(forKey: SpiderGenesisPolicy.recoveryKey(account: ticket.rootAccountID)) } }
        .onChange(of: phase) { _, value in if value == .background { clear() } }
        .onChange(of: access.identitySessionEpoch) { _, _ in clear(); confirmed = false }
        .onChange(of: access.unlocked) { _, value in if !value { clear() } }
        .onDisappear { clear() }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
            if UIScreen.main.isCaptured { clear() }
        }
        .modifier(SIDPrivacyShield())
        .accessibilityHidden(phase != .active)
        .overlay { if phase != .active && !words.isEmpty { WalletTheme.canvas.ignoresSafeArea() } }
    }
    private func reveal() {
        guard !busy, phase == .active, !UIScreen.main.isCaptured, let ticket = access.identityTicket else { return }
        let attempt = UUID(); generation = attempt; busy = true; notice = ""
        let auth = LAContext(); context = auth
        job = Task { @MainActor in
            defer { auth.invalidate(); if generation == attempt { busy = false; context = nil; job = nil } }
            do {
                let result = try await Task.detached(priority: .userInitiated) { try WalletVault.revealForSigning(id: ticket.rootAccountID, reason: "Spider ID recovery", context: auth) }.value
                guard generation == attempt, !Task.isCancelled, !UIScreen.main.isCaptured, access.isCurrentIdentity(ticket, active: phase != .background), result.count == 24 else { return }
                let decoys = try WalletVault.makeNewPhrase(wordCount: 24)
                guard let check = RecoveryChallenge(words: result, decoys: RecoveryInputModel.tokens(decoys)) else { throw WalletVault.VaultError.invalidPhrase }
                revealedTicket = ticket; words = result; challenge = check
            } catch { if generation == attempt { notice = sidText("Не удалось открыть фразу. Подтверди доступ и повтори.", "Could not reveal phrase. Authenticate and try again.") } }
        }
    }
    private func clear() { generation = UUID(); job?.cancel(); job = nil; context?.invalidate(); context = nil; words = []; challenge = nil; revealedTicket = nil; answers = ["", "", ""]; verifying = false; busy = false }
}
