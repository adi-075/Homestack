import AppKit
import SwiftUI

struct VMRowView: View {
    @EnvironmentObject var state: AppState
    let vm: VM
    let job: Job?

    @LocalState private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            DistroBadge(distro: state.distro(for: vm), desktop: vm.isDesktop, dimmed: !vm.isRunning)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(vm.name).font(.body.weight(.semibold))
                    StatusChip(status: job.map { $0.action.capitalized + "…" } ?? vm.status, busy: job != nil)
                    if vm.needsReboot == true {
                        Image(systemName: "arrow.clockwise.circle.fill").font(.caption).foregroundStyle(.orange)
                            .help("Updates installed; restart this VM to finish")
                    }
                    if vm.keepAwake == true {
                        Image(systemName: "cup.and.saucer.fill").font(.caption2).foregroundStyle(.secondary)
                            .help("Keep awake: idle auto-stop is off")
                    }
                }
                Text("\(state.distro(for: vm)?.name ?? "Linux") · \(vm.cpus) CPU · \(vm.memoryGib.gb) · \(vm.diskGib.gb)"
                     + (vm.isShared ? " · shared net" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                if let job, job.step != nil || job.elapsed != nil {
                    Text([job.step, job.elapsed].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.blue)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if vm.managed == false {
                    Text("Not made by Homestack: shells and screens won't open. Delete it and use New VM.")
                        .font(.caption2).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 4)

            if vm.isRunning, let u = vm.usage, u.history.count > 1 {
                VStack(alignment: .trailing, spacing: 1) {
                    Sparkline(values: u.history)
                    Text("\(Int(u.cpuPct ?? 0))%").font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary)
                }
                .help(usageHelp(u))
            }

            if job != nil {
                ProgressView().controlSize(.small)
            } else {
                actions
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Color.primary.opacity(0.06) : Color.clear))
        .onHover { hovering = $0 }
    }

    private func usageHelp(_ u: Usage) -> String {
        var parts = ["CPU now \(Int(u.cpuPct ?? 0))%, average \(Int(u.cpuAvg ?? 0))%"]
        if let m = u.memUsedGib { parts.append(String(format: "RAM used %.1f GB", m)) }
        parts.append(u.sessions == 1 ? "1 person connected" : "\(u.sessions) people connected")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var actions: some View {
        if vm.isRunning {
            if vm.isDesktop {
                Button { Task { await state.openDesktop(vm) } } label: { Image(systemName: "rectangle.on.rectangle") }
                    .help("View screen (Screen Sharing)")
            }
            Button { state.connect(to: vm) } label: { Image(systemName: "terminal") }
                .help("Open a shell in \(state.connectApp.label)")
            Button { Task { await state.stop(vm) } } label: { Image(systemName: "stop.fill") }
                .help("Stop")
        } else {
            Button { Task { await state.start(vm) } } label: { Image(systemName: "play.fill") }
                .help("Start")
        }
        VMMoreMenu(vm: vm, job: job)
    }
}

/// Everything you can do with a VM, in one menu. Used by the menu bar rows and the main window.
struct VMMoreMenu: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    let vm: VM
    let job: Job?

    var body: some View {
        Menu {
            if vm.isDesktop {
                Button("View screen") { Task { await state.openDesktop(vm) } }
                    .disabled(!vm.isRunning)
            }
            ForEach(ConnectApp.allCases) { app in
                Button("Open shell in \(app.label)") { state.connect(to: vm, with: app) }
                    .disabled(!vm.isRunning)
            }
            Button("Copy SSH command") { Connect.copyCommand(vm) }
            if state.isHost, vm.folder != nil {
                Button("Show in Finder") { state.showInFinder(vm) }
            }
            Button("Open ports…") { show("ports") }
                .disabled(!vm.isRunning)
            Divider()
            Button("Take snapshot") { Task { await state.takeSnapshot(vm) } }
            Button("Snapshots…" + ((vm.snapshots ?? 0) > 0 ? " (\(vm.snapshots ?? 0))" : "")) { show("snapshots") }
            Button("Clone…") { Task { await state.clone(vm) } }
            Button("Export as .hsvm file…") { Task { await state.export(vm) } }
            Divider()
            Button("Install updates") { Task { await state.update(vm, reboot: false) } }
                .disabled(!vm.isRunning)
            Button("Install updates and restart if needed") { Task { await state.update(vm, reboot: true) } }
                .disabled(!vm.isRunning)
            Divider()
            if vm.isDesktop {
                Button("View screen with Screen Sharing") { Task { await state.openDesktop(vm, useVNC: true) } }
                    .disabled(!vm.isRunning)
            }
            if vm.engine == "qemu" {
                Button("View VM screen (from power-on)") { Task { await state.openConsole(vm) } }
                    .disabled(!vm.isRunning && job == nil)  // also while it boots: shows where it's stuck
            }
            Button("Change hostname…") { state.changeHostname(vm) }
                .disabled(!vm.isRunning)
            Button(vm.keepAwake == true ? "Allow auto-stop" : "Keep awake (no auto-stop)") {
                Task { await state.toggleKeepAwake(vm) }
            }
            Divider()
            Button("Delete…", role: .destructive) { Task { await state.delete(vm) } }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
    }

    private func show(_ window: String) {
        state.focusVM = vm.name
        openWindow(id: window)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Tiny CPU history line (last hour, one point per minute).
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { g in
            Path { p in
                let pts = Array(values.suffix(30))
                guard pts.count > 1 else { return }
                for (i, v) in pts.enumerated() {
                    let x = g.size.width * CGFloat(i) / CGFloat(pts.count - 1)
                    let y = g.size.height * (1 - CGFloat(min(max(v, 0), 100)) / 100)
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
        .frame(width: 44, height: 14)
    }
}

struct StatusChip: View {
    let status: String
    var busy = false

    var body: some View {
        Text(status)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.18)))
            .foregroundStyle(color)
    }

    private var color: Color {
        if busy { return .blue }
        switch status {
        case "Running": return .green
        case "Stopped": return .secondary
        case "Broken": return .red
        default: return .orange
        }
    }
}
