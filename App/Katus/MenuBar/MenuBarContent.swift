import KatusCore
import SwiftUI

struct MenuBarContent: View {
    let delegate: AppDelegate
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.connection {
        case .online: Text(statusLine)
        case .connecting: Text("Connecting to the engine…")
        case .offline: Text("Engine not running")
        }

        if model.connection == .offline {
            Button("Start engine", action: model.restartEngine)
        }

        if !model.runningJobs.isEmpty {
            Divider()
            ForEach(model.runningJobs) { job in
                Button(job.title) { show(.job(job.id)) }
            }
        }

        Divider()
        Button("Ask Katus", action: showPanel)
        Button("New Job") { show(.newJob) }
        Button("Open Katus") { show(model.selection) }
            .keyboardShortcut("0")
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Katus", action: quit)
            .keyboardShortcut("q")
    }

    private var statusLine: String {
        let running = model.runningJobs.count
        return running == 0 ? "Ready, press \(HotKey.Combo.standard.display)" : "\(running) running"
    }

    private func showPanel() {
        delegate.panel.show()
    }

    private func show(_ item: SidebarItem?) {
        model.selection = item
        delegate.openMainWindow?()
        NSApp.activate()
    }

    private func quit() {
        NSApp.terminate(nil)
    }
}
