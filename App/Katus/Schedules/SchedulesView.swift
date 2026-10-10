import KatusCore
import SwiftUI

/// The requests Katus sends on its own, with when each runs next and what its last run did.
struct SchedulesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Schedule?
    @State private var deleting: Schedule?
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            if model.schedules.isEmpty {
                ContentUnavailableView {
                    Label("No schedules", systemImage: "clock.arrow.circlepath")
                } description: {
                    Text("Katus can send a request on its own at set times, like a morning digest or a check every few hours. You can also ask an agent to set one up.")
                } actions: {
                    Button("New Schedule", action: create)
                }
            } else {
                List {
                    ForEach(model.schedules) { schedule in
                        ScheduleRow(schedule: schedule, edit: { editing = schedule }, delete: { ask(toDelete: schedule) })
                    }
                }
            }
        }
        .navigationTitle("Schedules")
        .toolbar {
            Button("New Schedule", systemImage: "plus", action: create)
                .help("Add a request Katus sends on its own")
        }
        .sheet(item: $editing) { schedule in
            ScheduleEditor(schedule: schedule, isNew: !model.schedules.contains { $0.id == schedule.id })
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this schedule")?", isPresented: $confirmingDelete, presenting: deleting) { schedule in
            Button("Delete", role: .destructive) { delete(schedule) }
        } message: { _ in
            Text("It stops running. The jobs it already ran stay.")
        }
        // Runs move the next and last times on while the list is open.
        .task {
            while !Task.isCancelled {
                await model.refresh(.schedules)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func create() {
        editing = Schedule(name: "", prompt: "", rule: .daily(at: [8 * 60]))
    }

    private func ask(toDelete schedule: Schedule) {
        deleting = schedule
        confirmingDelete = true
    }

    private func delete(_ schedule: Schedule) {
        Task {
            do {
                try await model.delete(schedule)
            } catch {
                model.actionError = "Could not delete the schedule: \(error.localizedDescription)"
            }
        }
    }
}
