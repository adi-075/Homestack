import AppKit
import SwiftUI

struct MenuView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            content
            if let busy = state.busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.caption).foregroundStyle(.secondary)
                }
            }
            JobFailureBanner()
            UpdateBanner()
            if let note = state.versionMismatch {
                Label(note, systemImage: "arrow.down.circle")
                    .font(.caption)
                    .foregroundStyle(.blue)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let err = state.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .background(FitWindowToContent(trigger: layoutKey))
        .onAppear { state.menuOpened() }
        .onDisappear { state.menuClosed() }
    }

    /// Changes whenever something that affects the menu's height changes.
    private var layoutKey: Int {
        var h = Hasher()
        h.combine(state.vms.map(\.name))
        h.combine(state.pending.map { "\($0.key):\($0.value.step ?? "")" }.sorted())
        h.combine(state.lastError)
        h.combine(state.jobFailure)
        h.combine(state.versionMismatch)
        h.combine(state.busy)
        h.combine(state.update?.latest)
        h.combine(state.isOnline)
        return h.finalize()
    }

    // MARK: pieces

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(statusColor).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text("Homestack").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let lim = state.limits, state.isOnline {
                MemoryGauge(used: state.runningMemory, total: lim.totalMemoryGib)
            }
            Button {
                Task { await state.refresh() }
            } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !state.paired && !state.isConfigured {
            VStack(alignment: .leading, spacing: 8) {
                Text("Let's set up Homestack.").font(.body.weight(.medium))
                Text("Run VMs on this Mac, or on another Mac you own. About 5 minutes.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Start the guided tour") { open("tour") }
                    .buttonStyle(.borderedProminent)
            }
        } else if !state.isConfigured {
            VStack(alignment: .leading, spacing: 6) {
                Text("Setup isn't finished.").foregroundStyle(.secondary)
                Button("Open Settings") { open("settings") }
            }
        } else if state.vms.isEmpty && upcoming.isEmpty {
            HStack {
                if state.isOnline {
                    Text("No VMs yet.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Create your first VM") { open("create") }
                } else {
                    ProgressView().controlSize(.small)
                    Text("Connecting…").foregroundStyle(.secondary)
                }
            }
        } else {
            // A ScrollView inside a menu bar window collapses to almost no height, so only
            // scroll when there are many VMs, and then give it a real height.
            if state.vms.count + upcoming.count <= 5 {
                vmList
            } else {
                ScrollView { vmList }
                    .frame(height: 330)
            }
        }
    }

    private var upcoming: [(name: String, job: Job)] { state.upcomingVMs }

    private var vmList: some View {
        VStack(spacing: 6) {
            ForEach(upcoming, id: \.name) { item in
                UpcomingVMRow(name: item.name, job: item.job)
            }
            ForEach(state.vms) { vm in
                VMRowView(vm: vm, job: state.pending[vm.name])
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Button { open("create") } label: { Label("New VM", systemImage: "plus") }
                .disabled(!state.isOnline)
            Button { open("schedules") } label: { Label("Schedules", systemImage: "calendar.badge.clock") }
                .disabled(!state.isOnline)
            Button { open("main") } label: { Label("Open", systemImage: "macwindow") }
                .disabled(!state.isConfigured)
                .help("Open the Homestack window")
            Spacer()
            Menu {
                Button("Import a VM (.hsvm)…") { state.importVM() }
                    .disabled(!state.isOnline)
                Button("Import a disk image (.qcow2, .vmdk, .ova…)…") { state.importImage() }
                    .disabled(!state.isOnline)
                Button("Install updates on all running VMs") { Task { await state.updateAll(reboot: false) } }
                    .disabled(!state.isOnline)
                Divider()
                if state.isHost {
                    Button("Host tools…") { open("host") }
                }
                Button("Settings…") { open("settings") }
                Button("Check for updates…") { Task { await state.checkForUpdates(manual: true) } }
                Button("Guided tour…") { open("tour") }
                if !state.isHost {
                    Divider()
                    if state.isOnline || state.tunnel.state == .connecting {
                        Button("Disconnect") { state.disconnect() }
                    } else {
                        Button("Connect") { state.ensureConnected() }
                    }
                }
                Divider()
                Button("Quit Homestack") { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
        }
        .buttonStyle(.borderless)
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }

    private var statusColor: Color {
        if state.isHost { return state.isOnline ? .green : (state.isConfigured ? .red : .gray) }
        switch state.tunnel.state {
        case .up: return .green
        case .connecting: return .yellow
        case .failed: return .red
        case .stopped: return .gray
        }
    }

    private var statusText: String {
        if state.isHost {
            return state.isOnline ? "VMs on this Mac" + (state.agentVersion.map { " · v\($0)" } ?? "")
                : (state.isConfigured ? "Agent not answering" : "Not set up yet")
        }
        switch state.tunnel.state {
        case .up: return "Connected via \(state.route)" + (state.agentVersion.map { " · v\($0)" } ?? "")
        case .connecting: return "Connecting via \(state.route.isEmpty ? "…" : state.route)…"
        case .failed: return "Can't reach the host Mac, retrying"
        case .stopped: return state.paired ? "Idle (connects when you open this menu)" : "Not set up yet"
        }
    }
}

struct MemoryGauge: View {
    let used: Double
    let total: Double

    var body: some View {
        Gauge(value: min(used, total), in: 0...max(total, 0.5)) {
            EmptyView()
        } currentValueLabel: {
            Text(String(format: "%.1f", used)).font(.system(size: 9).monospacedDigit())
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(used / max(total, 0.5) > 0.85 ? Color.orange : Color.accentColor)
        .scaleEffect(0.55)
        .frame(width: 30, height: 30)
        .help(String(format: "%.1f of %.1f GB RAM used by running VMs", used, total))
    }
}
