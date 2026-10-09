import KatusCore
import SwiftUI

@main
struct KatusApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Katus", id: "main") {
            MainWindow()
                .environment(delegate.model)
                .background(WindowOpenerBridge(delegate: delegate))
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                NewJobCommand(model: delegate.model)
            }
        }

        MenuBarExtra {
            MenuBarContent(delegate: delegate)
                .environment(delegate.model)
        } label: {
            MenuBarIcon(model: delegate.model)
        }

        Settings {
            SettingsView()
                .environment(delegate.model)
        }
    }
}
