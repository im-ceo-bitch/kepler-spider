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
        guard SpyderPushOpen.accepts(payload) else { return [] }
        return await MainActor.run {
            guard UserDefaults.standard.bool(forKey: SpyderPushOpen.preference) else { return [] }
            NotificationCenter.default.post(name: .spyderChatWakeRequested, object: nil)
            return [.banner]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              SpyderPushOpen.accepts(response.notification.request.content.userInfo) else { return }
        // In-memory handoff also covers launch before SwiftUI subscribes.
        await MainActor.run {
            guard UserDefaults.standard.bool(forKey: SpyderPushOpen.preference) else { return }
            SpyderInboxWake.pending.receive()
            NotificationCenter.default.post(name: .spyderChatOpenRequested, object: nil)
        }
    }
}
