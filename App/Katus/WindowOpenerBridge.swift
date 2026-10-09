import SwiftUI

/// Hands SwiftUI's `openWindow` to AppKit code (the quick panel, services, URLs).
struct WindowOpenerBridge: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear.onAppear {
            delegate.openMainWindow = { openWindow(id: "main") }
        }
    }
}
