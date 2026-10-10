import KatusCore
import SwiftUI

/// A call the on-device model let through, with its reason, so the user can check it.
struct GuardLine: View {
    let event: Event

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "checkmark.shield")
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(event.data?["reason"]?.string ?? "Allowed").font(.callout).foregroundStyle(.secondary)
        }
        .help("Allowed by the guard: \(event.text ?? "")")
    }
}
