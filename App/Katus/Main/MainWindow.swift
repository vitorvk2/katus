import KatusCore
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(selection: $model.selection)
                .navigationSplitViewColumnWidth(min: 240, ideal: 290)
        } detail: {
            switch model.selection {
            case .job(let id):
                JobDetail(jobID: id)
                    .id(id)
            case .routing:
                RoutingLog()
            case .memory:
                MemoryView()
            case .schedules:
                SchedulesView()
            case .newJob, nil:
                NewJobView()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.connection == .offline { EngineBanner() }
        }
        .sheet(item: $model.review) { review in
            ChangesSheet(jobID: review.jobID)
        }
        .alert("Something went wrong", item: $model.actionError) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
    }
}
