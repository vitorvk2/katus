import KatusCore
import SwiftUI

struct PanelJobFooter: View {
    let jobID: String
    let status: JobStatus?
    let controller: QuickPanelController
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            if let status {
                Text(status.label).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if status == .running {
                Button("Stop", action: stop)
            }
            Button("Open in Katus", action: open)
                .keyboardShortcut("o", modifiers: .command)
        }
        .buttonStyle(.borderless)
    }

    private func stop() {
        model.cancel(jobID)
    }

    private func open() {
        controller.open(jobID)
    }
}
