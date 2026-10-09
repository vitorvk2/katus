import SwiftUI

/// Filled while any job is running.
struct MenuBarIcon: View {
    let model: AppModel

    var body: some View {
        let running = model.runningJobs.count
        Image(systemName: running > 0 ? "point.3.filled.connected.trianglepath.dotted" : "point.3.connected.trianglepath.dotted")
            .accessibilityLabel(running > 0 ? "Katus, \(running) running" : "Katus")
    }
}
