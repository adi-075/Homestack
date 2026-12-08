import SwiftUI

enum WhenChoice: String, CaseIterable, Identifiable {
    case now, once, daily
    var id: String { rawValue }
    var label: String {
        switch self {
        case .now: return "Now"
        case .once: return "Once at…"
        case .daily: return "Every day at…"
        }
    }
}

struct CreateVMView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @LocalState private var name = ""
    @LocalState private var kind = "server"
    @LocalState private var desktopStyle = "xfce"
    @LocalState private var hostname = ""
    @LocalState private var distroID = "ubuntu"
    @LocalState private var engine = ""
    @LocalState private var sharedNetwork = false
    @LocalState private var cpus = 2
    @LocalState private var memory = 2.0
    @LocalState private var disk = 20.0
    @LocalState private var when: WhenChoice = .now
    @LocalState private var date = Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? .now
    @LocalState private var days: Set<Int> = Set(0..<5)
    @LocalState private var busy = false
    @LocalState private var error: String?

    private var lim: Limits? { state.limits }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text("web1"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: name) { name = $0.lowercased() }
                TextField("Hostname", text: $hostname, prompt: Text(name.isEmpty ? "optional" : "lima-\(name)"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: hostname) { hostname = $0.lowercased() }
                    .help("The name the VM calls itself. Leave empty for lima-<name>. You can change it later.")
                if !name.isEmpty && !VMName.isValid(name) {
                    Text("Use lowercase letters, numbers and dashes. Start with a letter.")
                        .font(.caption).foregroundStyle(.red)
                }
            }

            Section("Distro") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(state.distros) { d in
                        Button { selectDistro(d) } label: {
                            VStack(spacing: 4) {
                                DistroBadge(distro: d, size: 30)
                                Text(d.name).font(.caption2).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(6)
                            .background(RoundedRectangle(cornerRadius: 8)
                                .stroke(distroID == d.id ? Color.accentColor : Color.secondary.opacity(0.2),
                                        lineWidth: distroID == d.id ? 2 : 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let d = currentDistro, !d.autoUpdates {
                    Text("\(d.name) doesn't patch itself. Use Install updates, or add an update schedule.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Type") {
                Picker("Kind", selection: $kind) {
                    Label("Server", systemImage: "server.rack").tag("server")
                    Label("Desktop", systemImage: "display").tag("desktop")
                }
                .pickerStyle(.segmented)
                .disabled(currentDistro?.desktop == false || !desktopsAllowed)
                .onChange(of: kind) { k in
                    if k == "desktop" {
                        memory = max(memory, lim?.desktopMinMemoryGib ?? 2)
                        disk = max(disk, Double(lim?.desktopMinDiskGib ?? 15))
                    }
                }
                if kind == "desktop" && styles.count > 1 {
                    Picker("Desktop", selection: $desktopStyle) {
                        ForEach(styles) { st in Text(st.name).tag(st.id) }
                    }
                    .onChange(of: desktopStyle) { _ in memory = max(memory, minMemory) }
                }
                if !desktopsAllowed {
                    Text("Desktop VMs need a Mac with 16 GB+ memory and 8+ cores (newer than a plain M1).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(kind == "desktop"
                     ? "\(currentDistro?.name ?? "Linux") with the \(styleName) desktop. Opens in Screen Sharing. First boot takes a few extra minutes."
                     : (currentDistro?.desktop == false
                        ? "\(currentDistro?.name ?? "This distro") is server-only in Homestack. Connect with Terminal or VS Code."
                        : "\(currentDistro?.name ?? "Linux") server. Connect with Terminal or VS Code."))
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Engine", selection: $engine) {
                    ForEach(engines, id: \.self) { e in
                        Text(e == "vz" ? "Apple Virtualization (fastest)" : "QEMU (most flexible)").tag(e)
                    }
                }
                Toggle("Shared network (VMs can talk to each other)", isOn: $sharedNetwork)
                if sharedNetwork {
                    Text("Other shared-network VMs reach this one at lima-\(name.isEmpty ? "<name>" : name).internal. "
                         + "Your home network stays blocked.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("Size") {
                HStack {
                    ForEach(presets) { preset in
                        Button(preset.name) { apply(preset.spec) }
                    }
                }
                Stepper("CPUs: \(cpus)", value: $cpus, in: 1...(lim?.maxCpus ?? 4))
                LabeledContent("Memory: \(memory.gb)") {
                    Slider(value: $memory, in: minMemory...max(minMemory, lim?.maxMemoryGib ?? 4), step: 0.5)
                        .frame(width: 180)
                }
                LabeledContent("Disk: \(Int(disk)) GB") {
                    Slider(value: $disk, in: minDisk...max(minDisk, Double(lim?.maxDiskGib ?? 40)), step: 5)
                        .frame(width: 180)
                }
                if let lim {
                    let after = state.runningMemory + memory
                    Text(String(format: "Running VMs use %.1f of %.1f GB. ", state.runningMemory, lim.totalMemoryGib)
                         + (after > lim.totalMemoryGib ? "Stop a VM first, or pick less memory." : "Fits."))
                        .font(.caption)
                        .foregroundStyle(after > lim.totalMemoryGib ? Color.orange : Color.secondary)
                }
                if let mem = lim?.hostMemoryGib, let cores = lim?.hostCpus, mem > 0 {
                    Text(String(format: "The Mac running your VMs has %.0f GB and %d cores. Homestack keeps some for macOS.",
                                mem.rounded(), cores))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section("When") {
                Picker("Create", selection: $when) {
                    ForEach(WhenChoice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if when == .once {
                    DatePicker("At", selection: $date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                } else if when == .daily {
                    DatePicker("Time", selection: $date, displayedComponents: .hourAndMinute)
                    DayPicker(days: $days)
                    Text("Tip: add a matching \"stop\" or \"delete\" schedule in Schedules.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Label("No shared folders · firewall on" + ((currentDistro?.autoUpdates ?? true) ? " · auto security updates" : "")
                      + ((lim?.blockLan ?? true) ? " · home network blocked" : ""),
                      systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let lim, lim.idleStopMinutes > 0 {
                    Label("Stops itself after \(lim.idleStopMinutes) min with nobody logged in.",
                          systemImage: "moon.zzz")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(when == .now ? "Create VM" : "Add Schedule") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!VMName.isValid(name) || busy || (when == .daily && days.isEmpty))
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 640, idealHeight: 860)  // tall enough to show sizes and the Create button
        .padding(.bottom, 8)
        .onAppear {
            if engine.isEmpty { engine = lim?.defaultEngine ?? "vz" }
            if state.limits == nil { Task { await state.refresh() } }
            if !desktopsAllowed { kind = "server" }
        }
        .onChange(of: state.limits) { _ in if !desktopsAllowed { kind = "server" } }
    }

    private var currentDistro: DistroInfo? { state.distros.first { $0.id == distroID } }

    /// Older agents don't say; assume yes so nothing disappears for them.
    private var desktopsAllowed: Bool { lim?.desktops ?? true }
    private var styles: [DesktopStyleInfo] { lim?.desktopStyles ?? [] }
    private var styleName: String { styles.first { $0.id == desktopStyle }?.name ?? "XFCE" }

    private func selectDistro(_ d: DistroInfo) {
        distroID = d.id
        if !d.desktop { kind = "server" }
    }

    private var engines: [String] {
        let list = lim?.engines ?? ["vz"]
        return list.isEmpty ? ["vz"] : list
    }

    private var minMemory: Double {
        guard kind == "desktop" else { return lim?.minMemoryGib ?? 0.5 }
        let styleMin = styles.first { $0.id == desktopStyle }?.minMemoryGib ?? 0
        return max(lim?.desktopMinMemoryGib ?? 2, styleMin)
    }

    private var minDisk: Double {
        Double(kind == "desktop" ? (lim?.desktopMinDiskGib ?? 15) : (lim?.minDiskGib ?? 5))
    }

    private struct Preset: Identifiable {
        let name: String
        let spec: VMSpec
        var id: String { name }
    }

    private var presets: [Preset] {
        [
            Preset(name: "Small", spec: VMSpec(cpus: 1, memoryGib: 1, diskGib: 10)),
            Preset(name: "Medium", spec: VMSpec(cpus: 2, memoryGib: 2, diskGib: 20)),
            Preset(name: "Large", spec: VMSpec(cpus: 2, memoryGib: 4, diskGib: 40)),
        ]
    }

    private func apply(_ s: VMSpec) {
        cpus = min(s.cpus, lim?.maxCpus ?? s.cpus)
        memory = max(minMemory, min(s.memoryGib, lim?.maxMemoryGib ?? s.memoryGib))
        disk = max(minDisk, Double(min(s.diskGib, lim?.maxDiskGib ?? s.diskGib)))
    }

    private func submit() {
        busy = true
        error = nil
        let chosenEngine: String? = engine.isEmpty ? nil : engine
        let style: String? = kind == "desktop" ? desktopStyle : nil
        let host: String? = hostname.trimmingCharacters(in: .whitespaces).isEmpty ? nil : hostname
        let spec = VMSpec(cpus: cpus, memoryGib: memory, diskGib: Int(disk), kind: kind, engine: chosenEngine,
                          distro: distroID, desktop: style, hostname: host)
        Task {
            defer { busy = false }
            do {
                switch when {
                case .now:
                    try await state.create(CreateVMRequest(name: name, cpus: cpus, memoryGib: memory, diskGib: Int(disk),
                                                           kind: kind, engine: chosenEngine, distro: distroID,
                                                           sharedNetwork: sharedNetwork, desktop: style,
                                                           hostname: host))
                case .once:
                    let w = When(type: "once", at: ISO8601DateFormatter.plain.string(from: date))
                    try await state.addSchedule(ScheduleRequest(action: "create", vm: name, when: w, spec: spec))
                case .daily:
                    try await state.addSchedule(ScheduleRequest(action: "create", vm: name, when: dailyWhen(date, days), spec: spec))
                }
                dismiss()
                name = ""
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

func dailyWhen(_ date: Date, _ days: Set<Int>) -> When {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm"
    return When(type: "daily", time: f.string(from: date), days: days.sorted(), tz: TimeZone.current.identifier)
}

/// Monday = 0 ... Sunday = 6, matching the agent.
struct DayPicker: View {
    @Binding var days: Set<Int>
    private let names = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { d in
                Toggle(names[d], isOn: Binding(
                    get: { days.contains(d) },
                    set: { on in if on { days.insert(d) } else { days.remove(d) } }
                ))
                .toggleStyle(.button)
            }
        }
    }
}
