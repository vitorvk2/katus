import SwiftUI

/// File > New Job (⌘N): opens the main window on a fresh job.
struct NewJobCommand: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Job", action: newJob)
            .keyboardShortcut("n")
    }

    private func newJob() {
        model.selection = .newJob
        openWindow(id: "main")
    }
}
