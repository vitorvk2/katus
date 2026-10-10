import SwiftUI

/// The cactus, filled while any job is running, with a count when agents wait for the user.
/// Template images, so the menu bar tints them.
struct MenuBarIcon: View {
    let model: AppModel

    var body: some View {
        let running = model.runningJobs.count
        let waiting = model.waitingJobIDs.count
        Group {
            if waiting > 0 {
                Label("\(waiting)", image: .menuBarIconActive)
                    .labelStyle(.titleAndIcon)
            } else {
                Image(running > 0 ? .menuBarIconActive : .menuBarIcon)
            }
        }
        .accessibilityLabel(waiting > 0 ? "Katus, \(waiting) waiting for you" : running > 0 ? "Katus, \(running) running" : "Katus")
    }
}
