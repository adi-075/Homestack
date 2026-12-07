import AppKit
import SwiftUI

/// The menu shown when Homestack runs on the host Mac itself: a small control room for
/// the host. It talks to the agent on this Mac directly (no SSH, no pairing).
struct HostMenuView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            if state.isConfigured {
                resources
                Divider()
                vmSection
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("This Mac runs Homestack, but its menu isn't connected yet.")
                    Text("In Terminal, in your Homestack folder, run:").font(.caption).foregroundStyle(.secondary)
                    Text("./host/install.sh --repair").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
            JobFailureBanner()
            UpdateBanner()
            if let err = state.lastError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(12)
        .frame(width: 360)
        .onAppear { state.menuOpened() }
        .onDisappear { state.menuClosed() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(state.isOnline ? Color.green : Color.red).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text("Homestack · Host").font(.headline)
                Text(state.isOnline
                     ? "Agent running" + (state.agentVersion.map { " · v\($0)" } ?? "")
                     : "Agent not answering")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button { Task { await state.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless)
                .help("Refresh")
        }
    }

    private var resources: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let h = state.hostInfo, let lim = state.limits {
                meter("Memory for VMs", used: h.runningMemoryGib, total: lim.totalMemoryGib,
                      detail: String(format: "%.1f of %.1f GB · macOS pressure: %@", h.runningMemoryGib,
                                     lim.totalMemoryGib, h.pressureText),
                      warn: (h.memoryPressure ?? 1) >= 2)
                meter("Disk for VMs", used: h.claimedDiskGib, total: Double(lim.totalDiskGibValue),
                      detail: String(format: "%.0f of %ld GB claimed · %.0f GB free on this Mac",
                                     h.claimedDiskGib, lim.totalDiskGibValue, h.freeDiskGib),
                      warn: h.freeDiskGib < 25)
                Text("\(h.running) of \(h.vms) VMs running · idle VMs stop after \(lim.idleStopMinutes) min")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack { ProgressView().controlSize(.small); Text("Reading this Mac…").foregroundStyle(.secondary) }
            }
        }
    }

    private func meter(_ title: String, used: Double, total: Double, detail: String, warn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).font(.caption.weight(.medium))
                Spacer()
                if warn { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            }
            ProgressView(value: min(used, max(total, 0.1)), total: max(total, 0.1))
                .tint(warn ? Color.orange : Color.accentColor)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var vmSection: some View {
        if state.vms.isEmpty {
            Text("No VMs yet. Create them from the Homestack menu on another Mac, or: homestack create web1")
                .font(.caption).foregroundStyle(.secondary)
        } else if state.vms.count <= 5 {
            vmList
        } else {
            ScrollView { vmList }.frame(height: 300)
        }
    }

    private var vmList: some View {
        VStack(spacing: 6) {
            ForEach(state.vms) { vm in VMRowView(vm: vm, job: state.pending[vm.name]) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack {
            Menu {
                Button("Stop all VMs") { Task { await state.stopAll() } }
                    .disabled(!state.vms.contains { $0.isRunning })
                Button("Install updates on all running VMs") { Task { await state.updateAll(reboot: false) } }
                    .disabled(!state.isOnline)
                Divider()
                Button("Restart agent…") { state.restartAgent() }
                Button("Check for updates…") { Task { await state.checkForUpdates(manual: true) } }
            } label: { Label("Manage", systemImage: "slider.horizontal.3") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            Menu {
                Button("Health check") { state.runHostScript("--check") }
                Button("Repair") { state.runHostScript("--repair") }
                Button("Update Homestack, Lima and QEMU") { state.runHostScript("--update") }
                Divider()
                Toggle("Open this menu at login", isOn: Binding(
                    get: { state.launchAtLogin }, set: { state.launchAtLogin = $0 }))
            } label: { Label("Maintenance", systemImage: "wrench.and.screwdriver") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            Spacer()
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                .buttonStyle(.borderless)
                .help("Quit the menu (VMs and the agent keep running)")
        }
    }
}
