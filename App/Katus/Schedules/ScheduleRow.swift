import KatusCore
import SwiftUI

struct ScheduleRow: View {
    let schedule: Schedule
    let edit: () -> Void
    let delete: () -> Void
    @Environment(AppModel.self) private var model
    @State private var enabled: Bool

    init(schedule: Schedule, edit: @escaping () -> Void, delete: @escaping () -> Void) {
        self.schedule = schedule
        self.edit = edit
        self.delete = delete
        _enabled = State(initialValue: schedule.enabled)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle("Run on schedule", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(enabled ? "Pause this schedule" : "Let this schedule run again")
            VStack(alignment: .leading, spacing: 3) {
                Text(schedule.name).font(.headline)
                Text(when).font(.callout).foregroundStyle(.secondary)
                Text(schedule.prompt).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 12) {
                    if let next = schedule.nextRunAt, schedule.enabled {
                        Text("Next run \(next.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("Paused")
                    }
                    if let last = schedule.lastJobID, model.job(last) != nil {
                        Button(lastRunTitle) { model.selection = .job(last) }
                            .buttonStyle(.link)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("Run Now", systemImage: "play.fill", action: runNow)
                .labelStyle(.iconOnly)
                .help("Run it now; the next run stays as it is")
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Edit…", systemImage: "pencil", action: edit)
                Button("Delete…", systemImage: "trash", role: .destructive, action: delete)
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button("Run Now", systemImage: "play.fill", action: runNow)
            Button("Edit…", systemImage: "pencil", action: edit)
            Divider()
            Button("Delete…", systemImage: "trash", role: .destructive, action: delete)
        }
        .onChange(of: enabled) {
            guard enabled != schedule.enabled else { return }
            Task {
                do {
                    try await model.setEnabled(schedule, enabled)
                } catch {
                    enabled = schedule.enabled
                    model.actionError = "Could not change the schedule: \(error.localizedDescription)"
                }
            }
        }
        .onChange(of: schedule.enabled) { enabled = schedule.enabled }
    }

    /// "Weekdays at 08:00 · Claude · new job each run".
    private var when: String {
        var parts = [schedule.rule.summary, schedule.destination?.displayName ?? "Automatic"]
        if let effort = schedule.effort { parts.append("\(effort.label.lowercased()) effort") }
        parts.append(schedule.continues ? "continues its job" : "new job each run")
        if schedule.isPrivate { parts.append("private") }
        return parts.joined(separator: ", ")
    }

    private var lastRunTitle: String {
        guard let last = schedule.lastRunAt else { return "Open the last run" }
        return "Last run \(last.formatted(.relative(presentation: .named)))"
    }

    private func runNow() {
        Task {
            do {
                try await model.runNow(schedule)
            } catch {
                model.actionError = "Could not run the schedule: \(error.localizedDescription)"
            }
        }
    }
}
