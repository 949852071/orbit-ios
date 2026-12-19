import Foundation
import UIKit
import UserNotifications

/// App 在后台还没被系统挂起时，用本地通知提醒“代理完成了”或“需要批准”。
/// iOS 会在后台很快断开网络连接，所以长时间离开时提醒不一定能到，详见 README。
@MainActor
final class Notifier {
    static let shared = Notifier()

    func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func notify(title: String, body: String) {
        guard UIApplication.shared.applicationState != .active else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
