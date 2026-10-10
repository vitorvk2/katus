import AppKit
import KatusCore
import UserNotifications

/// Announces permission requests while Katus is in the background, with Allow and Deny right in
/// the notification. Clicking it opens the job.
final class ApprovalNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let category = "approval"

    var onAnswer: ((String, ApprovalAnswer) -> Void)?
    var onOpen: ((String) -> Void)?
    private let center = UNUserNotificationCenter.current()
    private var authorized: Bool?

    func start() {
        center.delegate = self
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.category, actions: [
                UNNotificationAction(identifier: ApprovalAnswer.allow.rawValue, title: "Allow"),
                UNNotificationAction(identifier: ApprovalAnswer.deny.rawValue, title: "Deny", options: [.destructive]),
            ], intentIdentifiers: []),
        ])
    }

    func post(_ approval: Approval, jobTitle: String?) {
        Task {
            guard await isAuthorized() else { return }
            let content = UNMutableNotificationContent()
            content.title = approval.question
            content.subtitle = jobTitle ?? ""
            content.body = approval.detail
            content.categoryIdentifier = Self.category
            content.sound = .default
            content.userInfo = ["approval": approval.id, "job": approval.jobID]
            try? await center.add(UNNotificationRequest(identifier: approval.id, content: content, trigger: nil))
        }
    }

    func withdraw(_ approvalID: String) {
        center.removeDeliveredNotifications(withIdentifiers: [approvalID])
        center.removePendingNotificationRequests(withIdentifiers: [approvalID])
    }

    /// Asked once, the first time an agent needs an answer.
    private func isAuthorized() async -> Bool {
        if let authorized { return authorized }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        authorized = granted
        return granted
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let approval = info["approval"] as? String, let job = info["job"] as? String else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            if let answer = ApprovalAnswer(rawValue: action) {
                onAnswer?(approval, answer)
            } else {
                onOpen?(job)
            }
        }
    }

    /// While Katus is in front the request is already on screen, so no banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { NSApp.isActive } ? [] : [.banner, .sound]
    }
}
