import Foundation

/// One question an agent puts to the user, with the options it offers.
/// The shape of Claude Code's AskUserQuestion, which skills use.
public struct QuestionItem: Codable, Sendable, Equatable {
    public struct Option: Codable, Sendable, Equatable {
        public var label: String
        public var description: String?

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public var question: String
    public var header: String?
    public var options: [Option]
    public var multiSelect: Bool

    public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }

    /// Reads AskUserQuestion's input (`questions`), skipping entries it cannot use.
    public static func parse(_ input: JSONValue?) -> [QuestionItem] {
        (input?["questions"]?.array ?? []).compactMap { entry in
            guard let question = entry["question"]?.string else { return nil }
            let options = (entry["options"]?.array ?? []).compactMap { option in
                option["label"]?.string.map { Option(label: $0, description: option["description"]?.string) }
            }
            return QuestionItem(question: question, header: entry["header"]?.string, options: options,
                                multiSelect: entry["multiSelect"]?.bool ?? false)
        }
    }
}

/// Questions an agent is waiting on, as one request.
public struct UserQuestion: Codable, Sendable, Equatable, Identifiable, Awaitable {
    public var id: String
    public var jobID: String
    public var destination: Destination
    public var items: [QuestionItem]
    public var createdAt: Date
    /// The run that asked, when several agents work on the job.
    public var run: String?

    public init(jobID: String, destination: Destination, items: [QuestionItem]) {
        self.id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        self.jobID = jobID
        self.destination = destination
        self.items = items
        self.createdAt = .now
    }

    /// Rebuilds a waiting request from the event that announced it.
    public init?(event: Event) {
        guard event.kind == .question, event.data?["state"]?.string == "pending",
              let id = event.data?["question"]?.string, let destination = event.destination,
              let raw = event.data?["items"]?.compactText,
              let items = try? JSONDecoder().decode([QuestionItem].self, from: Data(raw.utf8)) else { return nil }
        self.id = id
        self.jobID = event.jobID
        self.destination = destination
        self.items = items
        self.createdAt = event.ts
        self.run = event.data?["run"]?.string
    }
}

/// The user's answers, by question text. Several picked options are joined with ", ".
public typealias QuestionAnswers = [String: String]

/// Puts questions to the user and waits; nil when nobody answered.
public typealias QuestionAsker = @Sendable ([QuestionItem]) async -> QuestionAnswers?
