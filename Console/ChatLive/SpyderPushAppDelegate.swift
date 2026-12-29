import Foundation
import UIKit
import UserNotifications

extension Notification.Name {
    static let spyderChatDeviceToken = Notification.Name("spyder.chat.apns.registered")
    static let spyderChatOpenRequested = Notification.Name("spyder.chat.push.open")
    static let spyderChatWakeRequested = Notification.Name("spyder.chat.push.wake")
}

@MainActor enum SpyderInboxWake {
    static var pending = SpyderPushOpen()
    private static var visible: Set<UUID> = []
    static func showingChats(_ value: Bool, scene: UUID) {
        if value { visible.insert(scene) } else { visible.remove(scene) }
    }
    static var chatsVisible: Bool { !visible.isEmpty }
}

/// No sender, text, link, peer, token or action is accepted as routing authority.
final class SpyderPushAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UserDefaults.standard.removeObject(forKey: "spyder.chat.push.open.pending")
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        NotificationCenter.default.post(name: .spyderChatDeviceToken, object: nil, userInfo: ["token": deviceToken])
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        NotificationCenter.default.post(name: .spyderChatDeviceToken, object: nil, userInfo: ["error": "registration"])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let payload = notification.request.content.userInfo
        guard payload["spyder_event"] as? String == "messenger_v2" else { return [.banner, .sound, .badge] }
        guard notification.request.trigger is UNPushNotificationTrigger,
              SpyderPushOpen.accepts(payload) else { return [] }
        let stamp = notification.date
        return await MainActor.run {
            guard UserDefaults.standard.bool(forKey: SpyderPushOpen.preference) else { return [] }
            guard SpyderInboxWake.pending.signal(delivered: stamp) else { return [] }
            NotificationCenter.default.post(name: .spyderChatWakeRequested, object: nil)
            return SpyderInboxWake.chatsVisible ? [] : [.banner]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              response.notification.request.trigger is UNPushNotificationTrigger,
              SpyderPushOpen.accepts(response.notification.request.content.userInfo) else { return }
        let stamp = response.notification.date
        // In-memory handoff also covers launch before SwiftUI subscribes.
        await MainActor.run {
            guard UserDefaults.standard.bool(forKey: SpyderPushOpen.preference) else { return }
            SpyderInboxWake.pending.receive()
            if SpyderInboxWake.pending.signal(delivered: stamp) {
                NotificationCenter.default.post(name: .spyderChatWakeRequested, object: nil)
            }
            NotificationCenter.default.post(name: .spyderChatOpenRequested, object: nil)
        }
    }
}
