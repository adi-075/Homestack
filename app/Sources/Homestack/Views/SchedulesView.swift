import SwiftUI

struct SchedulesView: View {
    @EnvironmentObject var state: AppState

    @LocalState private var action = "stop"
    @LocalState private var vmName = ""
    @LocalState private var when: WhenChoice = .daily
    @LocalState private var date = Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: .now) ?? .now
    @LocalState private var days: Set<Int> = Set(0..<7)
    @LocalState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Schedules").font(.title3.weight(.semibold))
            Text("Schedules run on the host Mac, so they work even when this Mac is asleep.")
                .font(.caption).foregroundStyle(.secondary)

            if state.schedules.isEmpty {
                Text("No schedules yet.").foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                List {
                    ForEach(state.schedules) { s in
                        HStack {
                            Image(systemName: icon(for: s.action)).frame(width: 18)
                            VStack(alignment: .leading) {
                                Text(s.summary)
                                Text(s.whenText).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                Task { await state.deleteSchedule(s) }
                            } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                        .opacity(s.enabled ? 1 : 0.5)
                    }
                }
                .frame(minHeight: 160)
            }

            GroupBox("Add a start / stop / update / delete schedule") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("", selection: $action) {
                            Text("Start").tag("start")
                            Text("Stop").tag("stop")
                            Text("Delete").tag("delete")
                            Text("Update").tag("update")
                        }
                        .labelsHidden()
                        .frame(width: 100)
                        Picker("", selection: $vmName) {
                            Text("Choose VM").tag("")
                            if action == "update" { Text("All VMs").tag("all") }
                            ForEach(state.vms) { Text($0.name).tag($0.name) }
                        }
                        .labelsHidden()
                        Picker("", selection: $when) {
                            Text("Once").tag(WhenChoice.once)
                            Text("Daily").tag(WhenChoice.daily)
                        }
                        .labelsHidden()
                        .frame(width: 90)
                    }
                    HStack {
                        if when == .once {
                            DatePicker("", selection: $date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden()
                        } else {
                            DatePicker("", selection: $date, displayedComponents: .hourAndMinute).labelsHidden()
                            DayPicker(days: $days)
                        }
                        Spacer()
                        Button("Add") { add() }
                            .disabled(vmName.isEmpty || (when == .daily && days.isEmpty))
                    }
                    Text("Tip: \"Update · All VMs · Daily (Sun)\" is a weekly patch window; VMs restart only if needed. "
                         + "To schedule a brand-new VM, use New VM and pick a time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(4)
            }

            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(16)
        .frame(width: 520)
    }

    private func icon(for action: String) -> String {
        switch action {
        case "create": return "plus.circle"
        case "start": return "play.circle"
        case "stop": return "stop.circle"
        case "update": return "arrow.down.circle"
        default: return "trash.circle"
        }
    }

    private func add() {
        error = nil
        let w = when == .once
            ? When(type: "once", at: ISO8601DateFormatter.plain.string(from: date))
            : dailyWhen(date, days)
        Task {
            do {
                try await state.addSchedule(ScheduleRequest(action: action, vm: vmName, when: w, spec: nil))
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
