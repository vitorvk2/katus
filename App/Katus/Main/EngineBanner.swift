import SwiftUI

/// Shown above everything while the engine is unreachable.
struct EngineBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Label("The engine is not running, so requests can't be sent.", systemImage: "bolt.horizontal.circle")
            Spacer()
            Button("Start engine", action: model.restartEngine)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.15))
    }
}
