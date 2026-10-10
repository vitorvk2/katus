import KatusCore
import SwiftUI

/// One agent's login in the container: whether it has one, and the way to make or remove it.
struct SandboxLoginRow: View {
    let agent: Destination
    let loggedIn: Bool?
    let detail: String?
    /// The katus command that logs it in, run in Terminal; nil when there is nothing to do here.
    let login: String?
    let remove: (() -> Void)?

    var body: some View {
        LabeledContent {
            HStack {
                if loggedIn == true, let remove {
                    Button("Log Out", role: .destructive, action: remove)
                }
                if let login {
                    Button(loggedIn == true ? "Log In Again…" : "Log In…") {
                        TerminalCommand.run(login, named: "login-\(agent.rawValue)")
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                DestinationMark(destination: agent)
                Group {
                    switch loggedIn {
                    case true?: Text(detail ?? "Logged in")
                    case false?: Text(agent == .codex ? "Log in to Codex on this Mac first" : "Not logged in")
                    case nil: Text("Checking…")
                    }
                }
                .font(.callout)
                .foregroundStyle(loggedIn == false ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
    }
}
