import Foundation
import SwiftUI

struct SpyderConversationSummary: Decodable, Identifiable {
    let peer: SpyderChatPerson
    let preferences: SpyderContactPreferences
    let last_message: SpyderEncryptedMessage?
    let unread_count: Int
    let online: Bool
    let typing: Bool
    // Legacy server JSON can never inject a locally authenticated preview.
    private enum CodingKeys: String, CodingKey { case peer, preferences, last_message, unread_count, online, typing }
    var nativeLastMessage: SpyderServerMessage? = nil
    var lastTimestamp: String? { nativeLastMessage?.created_at ?? last_message?.created_at }
    var id: String { peer.id }
}

enum SpyderMessageReceipt: String {
    case queued, sent, delivered, read
    init(deliveredAt: String?, readAt: String?, queued: Bool = false) {
        self = readAt != nil ? .read : (deliveredAt != nil ? .delivered : (queued ? .queued : .sent))
    }
    var title: String {
        switch self {
        case .queued: "Ожидает отправки"
        case .sent: "Отправлено"
        case .delivered: "Доставлено"
        case .read: "Прочитано"
        }
    }
}

enum SpyderConversationClock {
    static func text(_ input: String, locale: Locale = .current) -> String {
        guard let date = SpyderMessengerTimeline.date(input) else { return "" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
        }
        if calendar.isDateInYesterday(date) { return sidText("Вчера", "Yesterday", "Kecha") }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: Date())).day, (2...6).contains(days) {
            return date.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated))
        }
        return date.formatted(Date.FormatStyle(date: .numeric, time: .omitted, locale: locale))
    }
}

/// Read acknowledgements require a visible portion of a verified incoming row.
enum SpyderReadViewport {
    static func visibleIDs(frames: [String: CGRect], viewport: CGRect) -> Set<String> {
        guard !viewport.isEmpty else { return [] }
        return Set(frames.compactMap { id, rect -> String? in
            guard !rect.isEmpty else { return nil }
            let intersection = viewport.intersection(rect)
            return !intersection.isNull && intersection.width > 0 &&
                intersection.height >= min(24, rect.height * 0.5) ? id : nil
        })
    }
}

private struct SpyderChatSectionActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var spyderChatSectionActive: Bool {
        get { self[SpyderChatSectionActiveKey.self] }
        set { self[SpyderChatSectionActiveKey.self] = newValue }
    }
}

struct SpyderReceiptMark: View {
    let state: SpyderMessageReceipt
    let accent: Color
    var body: some View {
        Group {
            switch state {
            case .queued: Image(systemName: "clock")
            case .sent: Image(systemName: "checkmark")
            case .delivered: Image(systemName: "checkmark.circle")
            case .read: Image(systemName: "checkmark.circle.fill")
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(accent)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(LocalizedStringKey(state.title)))
    }
}
