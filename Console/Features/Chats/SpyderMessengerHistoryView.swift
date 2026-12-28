import SwiftUI
import UIKit

/// Search and shared links use only the current persona's verified, already-loaded history.
/// Queries and URLs never leave the device unless the user explicitly opens a link.
struct SpyderMessengerHistoryView: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    let peerID: String
    let onSelect: (String) -> Void
    @State private var query = ""
    @State private var owner: String?
    @State private var server: String?
    @State private var mode: Mode = .messages
    @State private var pendingURL: URL?

    private enum Mode: Hashable { case messages, links }
    private struct SharedLink: Identifiable, Sendable {
        let id: String
        let messageID: String
        let url: URL
    }
    private var currentScope: Bool {
        scenePhase == .active && owner != nil && owner == chat.activePersonaID && server == chat.serverAddress
    }
    private var history: [SpyderServerMessage] {
        guard currentScope else { return [] }
        return (chat.messageByPeer[peerID] ?? []).reversed().filter { $0.verified && (chat.usesCandidateEvents || !$0.text.hasPrefix(SpyderChatReaction.prefix)) }
    }
    private struct SearchInput: Equatable {
        let active: Bool
        let query: String
        let mode: Mode
        let rows: [SpyderServerMessage]
    }
    @State private var results: [SpyderServerMessage] = []
    @State private var links: [SharedLink] = []
    @State private var finished: SearchInput?
    private var input: SearchInput {
        SearchInput(active: currentScope, query: query.trimmingCharacters(in: .whitespacesAndNewlines), mode: mode, rows: history)
    }

    // One detector per pass. Avoid doing a complete detector pass in both
    // isEmpty and ForEach, and discard results if the visible snapshot changes.
    private nonisolated static func findLinks(_ rows: [SpyderServerMessage], term: String) async throws -> [SharedLink] {
        let detector = try NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var output: [SharedLink] = []
        for message in rows where message.verified && !message.text.hasPrefix("spyder:") {
            try Task.checkCancellation()
            let text = message.text
            let matches = detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for (index, match) in matches.enumerated() {
                guard let url = match.url, SpyderMessengerTimeline.isWebLink(url),
                      term.isEmpty || url.absoluteString.localizedCaseInsensitiveContains(term) else { continue }
                output.append(SharedLink(id: message.id + ":" + String(index), messageID: message.id, url: url))
            }
        }
        return output
    }
    private nonisolated static func findMessages(_ rows: [SpyderServerMessage], term: String) async throws -> [SpyderServerMessage] {
        guard !term.isEmpty else { return [] }
        var output: [SpyderServerMessage] = []
        for message in rows {
            try Task.checkCancellation()
            if message.verified && message.text.localizedCaseInsensitiveContains(term) { output.append(message) }
        }
        return output
    }
    @State private var failed = false
    static func safePreview(_ message: SpyderServerMessage) -> String {
        guard message.verified else { return "" }
        return message.text
    }

    var body: some View {
        let request = input
        return NavigationStack {
            List {
                Picker("Содержимое переписки", selection: $mode) {
                    Text("Сообщения").tag(Mode.messages)
                    Text("Ссылки").tag(Mode.links)
                }.pickerStyle(.segmented).listRowBackground(Color.clear)
                if finished != request {
                    ProgressView(sidText("Поиск…", "Searching…", "Qidirilmoqda…"))
                } else if failed {
                    Text(sidText("Не удалось найти ссылки. Попробуй ещё раз.", "Link search failed. Try again.", "Havolalar topilmadi. Qayta urining."))
                } else if mode == .links {
                    Section {
                        if links.isEmpty {
                            ContentUnavailableView("Нет ссылок", systemImage: "link", description: Text("Здесь появятся веб-ссылки из загруженных проверенных сообщений."))
                        }
                        ForEach(links) { link in
                            Button {
                                guard currentScope else { return }; pendingURL = link.url
                            } label: {
                                Label(link.url.absoluteString, systemImage: "link")
                                    .font(.subheadline).lineLimit(3).frame(minHeight: 44)
                            }.contextMenu {
                                Button("Показать сообщение") { select(link.messageID) }
                                Button("Скопировать ссылку") {
                                    guard currentScope else { return }
                                    UIPasteboard.general.setItems([["public.utf8-plain-text": link.url.absoluteString]],
                                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                                }
                            }
                        }
                    } footer: { Text("Ссылки не загружаются автоматически. Открытие внешнего сайта требует подтверждения.") }
                } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("Поиск по переписке", systemImage: "magnifyingglass",
                        description: Text("Введите текст. Поиск выполняется только в загруженных проверенных сообщениях."))
                } else if results.isEmpty {
                    ContentUnavailableView("Ничего не найдено", systemImage: "magnifyingglass",
                        description: Text("Попробуйте другой запрос. Более ранние сообщения могут отсутствовать на сервере."))
                } else {
                    ForEach(results) { message in
                        Button { select(message.id) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(chat.isOutgoing(message) ? "Вы" : "Собеседник").font(.caption.weight(.medium))
                                    Spacer()
                                    if let date = SpyderMessengerTimeline.date(message.created_at) {
                                        Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                                    }
                                }.foregroundStyle(WalletTheme.secondary)
                                Text(chat.usesCandidateEvents ? message.text : Self.safePreview(message)).font(.body).lineLimit(3)
                                    .foregroundStyle(WalletTheme.ink)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            .task(id: request) {
                finished = nil; failed = false; results = []; links = []
                guard currentScope else { return }
                do {
                    if !request.query.isEmpty { try await Task.sleep(for: .milliseconds(150)) }
                    switch request.mode {
                    case .messages:
                        let found = try await Self.findMessages(request.rows, term: request.query)
                        guard currentScope, !Task.isCancelled, input == request else { return }
                        results = found
                    case .links:
                        let found = try await Self.findLinks(request.rows, term: request.query)
                        guard currentScope, !Task.isCancelled, input == request else { return }
                        links = found
                    }
                    finished = request
                } catch {
                    guard currentScope, !Task.isCancelled, input == request else { return }
                    failed = true; finished = request
                }
            }
            .navigationTitle("Поиск в чате")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Сообщения и ссылки")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .alert("Открыть внешний сайт?", isPresented: Binding(get: { pendingURL != nil }, set: { if !$0 { pendingURL = nil } }), presenting: pendingURL) { url in
                Button("Открыть") { if currentScope && SpyderMessengerTimeline.isWebLink(url) { openURL(url) }; pendingURL = nil }
                Button("Отмена", role: .cancel) { pendingURL = nil }
            } message: { url in Text(url.absoluteString) }
            .onAppear { owner = chat.activePersonaID; server = chat.serverAddress }
            .onChange(of: chat.activePersonaID) { _, _ in close() }
            .onChange(of: chat.serverAddress) { _, _ in close() }
            .onChange(of: scenePhase) { _, phase in if phase != .active { close() } }
        }.spyderNativeSheetChrome()
    }
    private func select(_ id: String) {
        guard currentScope, history.contains(where: { $0.id == id }) else { return }
        onSelect(id); close()
    }
    private func close() {
        owner = nil; server = nil; query = ""; pendingURL = nil
        links = []; results = []; finished = nil; dismiss()
    }
}
