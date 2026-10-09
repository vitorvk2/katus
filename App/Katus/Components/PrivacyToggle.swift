import SwiftUI

/// Keeps a job on the local models.
struct PrivacyToggle: View {
    @Binding var isPrivate: Bool

    var body: some View {
        Toggle(isOn: $isPrivate) {
            Label(isPrivate ? "Private" : "Not private", systemImage: isPrivate ? "lock.fill" : "lock.open")
                .labelStyle(.iconOnly)
                .foregroundStyle(isPrivate ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 20)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .help(isPrivate ? "Private: this job stays on this Mac" : "Keep this job on this Mac")
    }
}
