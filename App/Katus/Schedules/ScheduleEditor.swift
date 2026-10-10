import KatusCore
import SwiftUI

/// Creates or changes a schedule: what it sends, when, and where its runs go.
struct ScheduleEditor: View {
    let isNew: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Schedule
    @State private var byInterval: Bool
    @State private var slots: [TimeSlot]
    @State private var weekdays: Set<Int>
    @State private var interval: Int
    @State private var error: String?
    @State private var saving = false

    static let intervals = [15, 30, 60, 120, 180, 240, 360, 480, 720]

    init(schedule: Schedule, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: schedule)
        _byInterval = State(initialValue: schedule.rule.interval != nil)
        let times = schedule.rule.times.isEmpty ? [8 * 60] : schedule.rule.times
        _slots = State(initialValue: times.map(TimeSlot.init(minutes:)))
        _weekdays = State(initialValue: Set(schedule.rule.weekdays))
        _interval = State(initialValue: schedule.rule.interval ?? 60)
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $draft.name, prompt: Text("Morning digest"))
                TextField("Request", text: $draft.prompt, prompt: Text("What to send each time, as you would type it"),
                          axis: .vertical)
                    .lineLimit(3...8)
            }
            Section("When") {
                Picker("Repeat", selection: $byInterval) {
                    Text("At times of day").tag(false)
                    Text("Every few hours").tag(true)
                }
                .pickerStyle(.segmented)
                if byInterval {
                    Picker("Every", selection: $interval) {
                        ForEach(Self.intervals, id: \.self) { minutes in
                            Text(ScheduleRule.every(minutes: minutes).summary.replacingOccurrences(of: "Every ", with: "")).tag(minutes)
                        }
                    }
                } else {
                    ForEach($slots) { $slot in
                        HStack {
                            DatePicker("Time", selection: $slot.date, displayedComponents: .hourAndMinute)
                            if slots.count > 1 {
                                Button("Remove Time", systemImage: "minus.circle") { slots.removeAll { $0.id == slot.id } }
                                    .labelStyle(.iconOnly)
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    Button("Add Time", systemImage: "plus") { slots.append(TimeSlot(minutes: 18 * 60)) }
                        .buttonStyle(.borderless)
                    WeekdayPicker(weekdays: $weekdays)
                }
            }
            Section("Runs") {
                LabeledContent("Agent") { DestinationPicker(selection: $draft.destination) }
                if draft.destination?.takesEffort == true {
                    LabeledContent("Effort") { EffortPicker(effort: $draft.effort) }
                }
                LabeledContent("Folder") { FolderPicker(folder: $draft.cwd) }
                LabeledContent("Project") { ProjectPicker(project: $draft.projectID) }
                Picker("Each run", selection: $draft.continues) {
                    Text("Starts a new job").tag(false)
                    Text("Continues the last run's job").tag(true)
                }
                Toggle("Keep on this Mac", isOn: $draft.isPrivate)
            }
            if let error {
                Text(error).foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 520)
        .navigationTitle(isNew ? "New Schedule" : "Edit Schedule")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save", action: save)
                    .disabled(saving || draft.name.trimmingCharacters(in: .whitespaces).isEmpty
                              || draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func save() {
        draft.rule = byInterval ? .every(minutes: interval) : .daily(at: slots.map(\.minutes), on: Array(weekdays))
        if draft.destination?.takesEffort != true { draft.effort = nil }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await model.save(draft)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// One time of day in the editor, as the date the time picker edits.
struct TimeSlot: Identifiable {
    let id = UUID()
    var date: Date

    init(minutes: Int) {
        date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
    }

    var minutes: Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
