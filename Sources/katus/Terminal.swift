import Foundation
import KatusCore

/// Terminal output: the reply goes to stdout, everything about the run goes to stderr,
/// so `katus ... > file` captures only the answer.
enum Terminal {
    static let colorOut = isatty(STDOUT_FILENO) == 1
    static let colorErr = isatty(STDERR_FILENO) == 1

    static func paint(_ text: String, _ code: String, err: Bool = true) -> String {
        (err ? colorErr : colorOut) ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text
    }

    static func dim(_ text: String) -> String { paint(text, "2") }
    static func bold(_ text: String, err: Bool = false) -> String { paint(text, "1", err: err) }

    static func out(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    static func err(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "dd/MM HH:mm"
        return f.string(from: date)
    }

    /// "2 files, +3 −1 on katus/fix-x-1a2b" for a turn's changes; the plain text for merges and pull requests.
    static func changesLine(_ event: Event) -> String {
        let text = event.text ?? ""
        guard event.data?["action"]?.string == "changed", let branch = event.data?["branch"]?.string else {
            return text + (event.data?["url"]?.string.map { ": \($0)" } ?? "")
        }
        return "\(text) on \(branch)"
    }

    static func decisionLine(_ event: Event) -> String {
        let data = event.data
        var parts = ["→ \(event.destination?.rawValue ?? "?")"]
        if let stage = data?["stage"]?.string { parts.append(stage) }
        if let model = data?["model"]?.string { parts.append(model) }
        if let confidence = data?["confidence"]?.double { parts.append(String(format: "%.2f", confidence)) }
        if let ms = data?["latencyMs"]?.int { parts.append("\(ms) ms") }
        var line = parts.joined(separator: " · ")
        if let reason = event.text, !reason.isEmpty { line += " · \(reason)" }
        if let id = data?["decisionID"]?.int { line += " · #\(id)" }
        return line
    }
}

/// Renders a followed job as it runs.
struct LiveRenderer {
    private var printedText = false
    private var midLine = false

    mutating func render(_ event: Event) {
        switch event.kind {
        case .decision:
            breakLine()
            Terminal.err(Terminal.dim(Terminal.decisionLine(event)) + "\n")
        case .text:
            guard var text = event.text else { return }
            // At the start of a line (e.g. right after a tool line) leading blank lines are just noise.
            if !midLine { text = String(text.drop(while: \.isNewline)) }
            guard !text.isEmpty else { return }
            Terminal.out(text)
            printedText = true
            midLine = !text.hasSuffix("\n")
        case .tool:
            breakLine()
            let detail = event.data?["detail"]?.string ?? ""
            Terminal.err(Terminal.dim("  · \(event.text ?? "tool")\(detail.isEmpty ? "" : ": \(detail)")") + "\n")
        case .reply:
            if !printedText, let text = event.text {
                Terminal.out(text)
                midLine = !text.hasSuffix("\n")
            }
            breakLine()
            printedText = false
        case .warning:
            breakLine()
            Terminal.err(Terminal.paint("! \(event.text ?? "")", "33") + "\n")
        case .error:
            breakLine()
            Terminal.err(Terminal.paint("✗ \(event.text ?? "")", "31") + "\n")
        case .proposal:
            breakLine()
            Terminal.err(Terminal.dim("  memories proposed for review: katus memory review") + "\n")
        case .approval:
            breakLine()
            let id = event.data?["approval"]?.string ?? ""
            let state = event.data?["state"]?.string ?? ""
            if state == "pending" {
                let tool = event.data?["tool"]?.string ?? "tool"
                Terminal.err(Terminal.paint("? \(event.destination?.rawValue ?? "agent") asks to use \(tool): \(event.text ?? "")", "35") + "\n")
                Terminal.err(Terminal.dim("  answer with: katus approve \(id), katus approve --all \(id) or katus deny \(id)") + "\n")
            } else {
                Terminal.err(Terminal.dim("  · \(state == "deny" ? "denied" : state == "expired" ? "expired" : "allowed")") + "\n")
            }
        case .changes:
            breakLine()
            Terminal.err(Terminal.dim("  · " + Terminal.changesLine(event)) + "\n")
        case .question:
            breakLine()
            let id = event.data?["question"]?.string ?? ""
            switch event.data?["state"]?.string {
            case "pending":
                for item in event.data?["items"]?.array ?? [] {
                    Terminal.err(Terminal.paint("? \(event.destination?.rawValue ?? "agent") asks: \(item["question"]?.string ?? "")", "35") + "\n")
                    let options = (item["options"]?.array ?? []).compactMap { $0["label"]?.string }
                    if !options.isEmpty { Terminal.err(Terminal.dim("  options: " + options.joined(separator: " / ")) + "\n") }
                }
                Terminal.err(Terminal.dim("  answer with: katus answer \(id) \"...\"") + "\n")
            case "answered":
                let answers = event.data?["answers"]?.object?.values.compactMap(\.string) ?? []
                Terminal.err(Terminal.dim("  · answered: " + answers.joined(separator: "; ")) + "\n")
            default:
                Terminal.err(Terminal.dim("  · nobody answered") + "\n")
            }
        case .guarded:
            breakLine()
            let decision = event.data?["decision"]?.string ?? ""
            let reason = event.data?["reason"]?.string ?? ""
            Terminal.err(Terminal.dim("  · guard \(decision == "allow" ? "allowed" : decision): \(event.text ?? "")\(reason.isEmpty ? "" : " (\(reason))")") + "\n")
        case .steer:
            breakLine()
            Terminal.err(Terminal.dim("  > \(event.text ?? "")") + "\n")
        case .terminal:
            guard let state = event.data?["state"]?.string else { return }
            breakLine()
            Terminal.err(Terminal.dim("  · terminal \(state): \(event.text ?? "")") + "\n")
        case .compact:
            breakLine()
            let note = event.data?["automatic"]?.bool == true
                ? "the context ran out: conversation compacted, trying again from its summary"
                : "conversation compacted; the next turn starts from its summary"
            Terminal.err(Terminal.dim("  " + note) + "\n")
        case .input, .session, .usage, .status, .capsule, .run, .progress:
            break
        }
    }

    private mutating func breakLine() {
        if midLine {
            Terminal.out("\n")
            midLine = false
        }
    }
}
