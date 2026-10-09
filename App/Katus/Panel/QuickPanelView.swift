import KatusCore
import SwiftUI

/// The Spotlight-like panel: input, context, and the job it started.
struct QuickPanelView: View {
    @Bindable var session: PanelSession
    let controller: QuickPanelController
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelInputRow(session: session, controller: controller, inputFocused: $inputFocused)

            if !session.context.isEmpty {
                ContextChips(items: $session.context)
            }

            if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            } else if session.showsHint {
                Text("Hold \(HotKey.Combo.standard.display) to talk. Start with @codex, @claude or @agy to pick the agent yourself.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }

            if let jobID = session.jobID {
                Divider()
                PanelJobView(jobID: jobID, controller: controller)
            }
        }
        .padding(Metrics.panelInset)
        .frame(width: Metrics.panelWidth)
        .glassEffect(.regular, in: .rect(cornerRadius: Metrics.panelCorner))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { controller.fit($0) }
        .onChange(of: session.focusRequest, initial: true) { inputFocused = true }
        .onExitCommand(perform: controller.hide)
        .background {
            // Shortcut that only makes sense while the panel is open.
            Button("New request", action: controller.newRequest)
                .keyboardShortcut("n", modifiers: .command)
                .hidden()
        }
    }
}
