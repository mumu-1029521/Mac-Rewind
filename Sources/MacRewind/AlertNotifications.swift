import Foundation
import Observation
@preconcurrency import UserNotifications

@MainActor @Observable
final class AlertNotifications: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated static let identifier = "org.macrewind.local.network-change"
    private let demo: Bool
    @ObservationIgnored private var center: UNUserNotificationCenter?
    @ObservationIgnored private var open: (@MainActor (UUID) -> Void)?
    @ObservationIgnored private var delivery: Task<Void, Never>?
    private(set) var status = "仅在应用内提醒。"
    private(set) var canRequest = false

    init(demo: Bool) {
        self.demo = demo
        super.init()
    }

    func install(open: @escaping @MainActor (UUID) -> Void) {
        guard !demo else { status = "演示模式仅在应用内提醒。"; return }
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            status = "当前仅在应用内提醒。使用打包版可开启系统通知。"
            return
        }
        self.open = open
        center = UNUserNotificationCenter.current()
        center?.delegate = self
    }

    func refresh() async {
        guard let center else { return }
        _ = update(await center.notificationSettings())
    }

    private func update(_ settings: UNNotificationSettings) -> Bool {
        canRequest = settings.authorizationStatus == .notDetermined
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            if settings.alertSetting == .enabled && settings.alertStyle != .none {
                status = "系统通知已开启。"
                return true
            }
            if settings.notificationCenterSetting == .enabled {
                status = "系统通知仅在通知中心显示。"
                return true
            }
            status = "系统通知样式已关闭，仅在应用内提醒。"
        case .notDetermined:
            status = "当前仅在应用内提醒，可另行允许系统通知。"
        case .denied:
            status = "仅在应用内提醒。可在「系统设置 → 通知 → Mac Rewind」中允许通知。"
        @unknown default:
            status = "系统通知不可用，仅在应用内提醒。"
        }
        return false
    }

    func request() async {
        guard let center, canRequest else { return }
        canRequest = false
        do {
            _ = try await center.requestAuthorization(options: [.alert])
            await refresh()
        } catch {
            status = "未能请求系统通知权限，仅在应用内提醒。"
            canRequest = true
        }
    }

    func post(id: UUID, summary: String) async {
        guard let center else { return }
        // Serialize replacements so late cleanup cannot remove a newer notification.
        let previous = delivery
        previous?.cancel()
        let task = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let settings = await center.notificationSettings()
            guard !Task.isCancelled, update(settings) else { return }
            let content = UNMutableNotificationContent()
            content.title = "网络配置已变化"
            content.body = summary
            content.userInfo = ["snapshot": id.uuidString]
            do {
                try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
            } catch {
                if !Task.isCancelled { status = "系统通知发送失败，请在应用内查看变化。" }
            }
            if Task.isCancelled { remove() }
        }
        delivery = task
        await task.value
    }

    func clear() {
        delivery?.cancel()
        remove()
    }

    private func remove() {
        center?.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        center?.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.identifier == Self.identifier ? [.banner, .list] : []
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier, request.identifier == Self.identifier,
              let raw = request.content.userInfo["snapshot"] as? String, let id = UUID(uuidString: raw) else { return }
        await open?(id)
    }
}
