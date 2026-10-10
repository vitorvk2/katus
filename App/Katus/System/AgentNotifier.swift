import AppKit
import KatusCore
import UserNotifications

/// Announces what agents need from the user while Katus is in the background: permission
/// requests with Allow and Deny, and questions with their options and a reply field.
/// Clicking a notification opens the job.
final class AgentNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let approvalCategory = "approval"
    static let replyCategory = "reply"

    var onApproval: ((String, ApprovalAnswer) -> Void)?
    var onAnswer: ((String, QuestionAnswers) -> Void)?
    var onOpen: ((String) -> Void)?
    /// The user answered a reply that asked something; the text continues the job.
    var onContinue: ((String, String) -> Void)?
    private let center = UNUserNotificationCenter.current()
    private var authorized: Bool?
    /// Question categories carry each question's options, so they are made per question.
    private var categories: [String: UNNotificationCategory] = [:]
    /// The questions behind open notifications, to turn a picked option back into an answer.
    private var questions: [String: UserQuestion] = [:]

    func start() {
        center.delegate = self
        categories[Self.approvalCategory] = UNNotificationCategory(identifier: Self.approvalCategory, actions: [
            UNNotificationAction(identifier: ApprovalAnswer.allow.rawValue, title: "Allow"),
            UNNotificationAction(identifier: ApprovalAnswer.deny.rawValue, title: "Deny", options: [.destructive]),
        ], intentIdentifiers: [])
        categories[Self.replyCategory] = UNNotificationCategory(identifier: Self.replyCategory, actions: [
            UNTextInputNotificationAction(identifier: "reply", title: "Reply…", textInputButtonTitle: "Send",
                                          textInputPlaceholder: "Your answer"),
        ], intentIdentifiers: [])
        center.setNotificationCategories(Set(categories.values))
    }

    /// A finished reply that asks the user something; answering continues the job.
    func postReply(jobID: String, destination: Destination?, question: String, jobTitle: String?) {
        let content = UNMutableNotificationContent()
        content.title = "\(destination?.displayName ?? "Katus") asks"
        content.subtitle = jobTitle ?? ""
        content.body = question
        content.categoryIdentifier = Self.replyCategory
        content.userInfo = ["job": jobID, "reply": true]
        deliver(content, id: "reply-" + jobID)
    }

    func post(_ approval: Approval, jobTitle: String?) {
        let content = UNMutableNotificationContent()
        content.title = approval.question
        content.subtitle = jobTitle ?? ""
        content.body = approval.detail
        content.categoryIdentifier = Self.approvalCategory
        content.userInfo = ["approval": approval.id, "job": approval.jobID]
        deliver(content, id: approval.id)
    }

    /// One question gets its options as buttons and a reply field; several only open the app.
    func post(_ question: UserQuestion, jobTitle: String?) {
        let content = UNMutableNotificationContent()
        content.title = "\(question.destination.displayName) asks"
        content.subtitle = jobTitle ?? ""
        content.userInfo = ["question": question.id, "job": question.jobID]
        if question.items.count == 1, let item = question.items.first {
            content.body = item.question
            let category = "question-\(question.id)"
            var actions: [UNNotificationAction] = item.multiSelect ? [] : item.options.prefix(3).enumerated().map { index, option in
                UNNotificationAction(identifier: "option-\(index)", title: option.label)
            }
            actions.append(UNTextInputNotificationAction(identifier: "reply", title: "Reply…", textInputButtonTitle: "Send",
                                                         textInputPlaceholder: "Your answer"))
            categories[category] = UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [])
            center.setNotificationCategories(Set(categories.values))
            content.categoryIdentifier = category
            questions[question.id] = question
        } else {
            content.body = question.items.map(\.question).joined(separator: "\n")
        }
        deliver(content, id: question.id)
    }

    func withdraw(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
        questions[id] = nil
        if categories.removeValue(forKey: "question-\(id)") != nil {
            center.setNotificationCategories(Set(categories.values))
        }
    }

    private func deliver(_ content: UNMutableNotificationContent, id: String) {
        content.sound = .default
        Task {
            guard await isAuthorized() else { return }
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    /// Asked once, the first time an agent needs the user.
    private func isAuthorized() async -> Bool {
        if let authorized { return authorized }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        authorized = granted
        return granted
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let job = info["job"] as? String else { return }
        let approval = info["approval"] as? String
        let question = info["question"] as? String
        let continues = info["reply"] as? Bool == true
        let action = response.actionIdentifier
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        await MainActor.run {
            if continues, let typed, !typed.trimmingCharacters(in: .whitespaces).isEmpty {
                onContinue?(job, typed)
            } else {
                handle(job: job, approval: approval, question: question, action: action, typed: typed)
            }
        }
    }

    private func handle(job: String, approval: String?, question id: String?, action: String, typed: String?) {
        if let approval, let answer = ApprovalAnswer(rawValue: action) {
            onApproval?(approval, answer)
            return
        }
        if let id, let question = questions[id], let item = question.items.first {
            if let typed, !typed.trimmingCharacters(in: .whitespaces).isEmpty {
                onAnswer?(id, [item.question: typed])
                return
            }
            if action.hasPrefix("option-"), let index = Int(action.dropFirst(7)), index < item.options.count {
                onAnswer?(id, [item.question: item.options[index].label])
                return
            }
        }
        onOpen?(job)
    }

    /// While Katus is in front the request is already on screen, so no banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { NSApp.isActive } ? [] : [.banner, .sound]
    }
}
