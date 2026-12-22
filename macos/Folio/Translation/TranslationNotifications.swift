import AppKit
import SwiftUI
import UserNotifications

final class TranslationNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = TranslationNotifications()

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert])
    }

    func isBlocked() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus == .denied ||
            (settings.authorizationStatus == .authorized && settings.alertSetting == .disabled &&
             settings.notificationCenterSetting == .disabled)
    }

    func post(_ summary: TranslationCompletion.Summary) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "PDF 翻译完成")
        if summary.isBatch {
            content.body = String(localized: "已保存 \(summary.saved)/\(summary.total) 份译文")
        }
        content.userInfo["item"] = summary.first.itemId
        if !summary.isBatch { content.userInfo["file"] = summary.first.fileId }
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            guard !self.isDisabledInFolio, await !self.isBlocked(), !self.isDisabledInFolio else { return }
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private var isDisabledInFolio: Bool { !AppDelegate.shared.model.settings.translationCompletionNotifications }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        defer { completionHandler() }
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let itemId = response.notification.request.content.userInfo["item"] as? String else { return }
        let fileId = response.notification.request.content.userInfo["file"] as? String
        Task { @MainActor in
            AppDelegate.shared.openTranslationNotification(itemId: itemId, fileId: fileId)
        }
    }
}

struct TranslationNotificationsRow: View {
    @Bindable var settings: AppSettings
    @State private var blocked = false

    var body: some View {
        Toggle("PDF 翻译完成通知", isOn: Binding(
            get: { settings.translationCompletionNotifications },
            set: { enabled in
                settings.translationCompletionNotifications = enabled
                guard enabled else { return }
                Task {
                    await TranslationNotifications.shared.requestPermission()
                    await refresh()
                }
            }
        ))
        .accessibilityIdentifier("translationCompletionNotifications")
        .task(id: settings.translationCompletionNotifications) { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        if settings.translationCompletionNotifications && blocked {
            LabeledContent {
                Button("打开系统通知设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } label: {
                Text("系统设置未允许 Folio 发送通知").foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() async {
        blocked = await TranslationNotifications.shared.isBlocked()
    }
}
