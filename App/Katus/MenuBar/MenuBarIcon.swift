import SwiftUI

/// The cactus, filled while any job is running. Template images, so the menu bar tints them.
struct MenuBarIcon: View {
    let model: AppModel

    var body: some View {
        let running = model.runningJobs.count
        Image(running > 0 ? .menuBarIconActive : .menuBarIcon)
            .accessibilityLabel(running > 0 ? "Katus, \(running) running" : "Katus")
    }
}
