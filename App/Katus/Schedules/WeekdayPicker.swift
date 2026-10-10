import KatusCore
import SwiftUI

/// The days a schedule runs on; none picked means every day.
struct WeekdayPicker: View {
    @Binding var weekdays: Set<Int>

    var body: some View {
        LabeledContent("Days") {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 4) {
                    ForEach(1...7, id: \.self) { day in
                        let on = weekdays.contains(day)
                        Button(ScheduleRule.weekdayNames[day - 1]) { toggle(day) }
                            .buttonStyle(.bordered)
                            .tint(on ? .accentColor : nil)
                            .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                Text(weekdays.isEmpty ? "Every day" : "Only on the days picked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func toggle(_ day: Int) {
        if weekdays.contains(day) { weekdays.remove(day) } else { weekdays.insert(day) }
    }
}
