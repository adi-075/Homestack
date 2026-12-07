import Charts
import SwiftUI

/// Live resources: the host's budget, and CPU / memory per VM.
struct MonitorView: View {
    @EnvironmentObject var state: AppState

    private var running: [VM] { state.vms.filter(\.isRunning) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hostCards
                cpuChart
                memoryChart
            }
            .padding(18)
        }
        .frame(minWidth: 560, minHeight: 460)
        .task {
            state.monitorVisible = true
            if !state.isHost { state.ensureConnected() }
            while !Task.isCancelled {
                await state.refresh()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
        .onDisappear { state.monitorVisible = false }
    }

    // MARK: host

    private var hostCards: some View {
        let h = state.hostInfo
        let lim = state.limits
        return HStack(spacing: 12) {
            card("Memory for VMs", value: h.map { String(format: "%.1f GB", $0.runningMemoryGib) } ?? "–",
                 detail: lim.map { String(format: "of %.1f GB budget", $0.totalMemoryGib) } ?? "",
                 fraction: (h?.runningMemoryGib ?? 0) / max(lim?.totalMemoryGib ?? 1, 0.5),
                 symbol: "memorychip")
            card("Free disk", value: h.map { String(format: "%.0f GB", $0.freeDiskGib) } ?? "–",
                 detail: h.map { String(format: "VMs claim %.0f GB", $0.claimedDiskGib) } ?? "",
                 fraction: nil, symbol: "internaldrive")
            card("Snapshots", value: h.map { String(format: "%.1f GB", $0.snapshotsGib ?? 0) } ?? "–",
                 detail: h.map { String(format: "exports %.1f GB", $0.exportsGib ?? 0) } ?? "",
                 fraction: nil, symbol: "camera.on.rectangle")
            card("macOS memory", value: h?.pressureText ?? "–", detail: "\(h?.running ?? 0) of \(h?.vms ?? 0) VMs on",
                 fraction: nil, symbol: "gauge.with.dots.needle.33percent")
        }
    }

    private func card(_ title: String, value: String, detail: String, fraction: Double?, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(fraction > 0.85 ? .orange : .accentColor)
            }
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    // MARK: per VM

    private struct Point: Identifiable {
        let id = UUID()
        let vm: String
        let minute: Int
        let cpu: Double
    }

    private var cpuPoints: [Point] {
        running.flatMap { vm -> [Point] in
            let h = vm.usage?.history ?? []
            return h.enumerated().map { Point(vm: vm.name, minute: $0.offset - h.count + 1, cpu: $0.element) }
        }
    }

    private var cpuChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CPU (last hour)").font(.headline)
            if cpuPoints.isEmpty {
                Text(running.isEmpty ? "No VMs running." : "Collecting… (one reading per minute)")
                    .foregroundStyle(.secondary).frame(height: 160)
            } else {
                Chart(cpuPoints) { p in
                    LineMark(x: .value("Minutes ago", p.minute), y: .value("CPU %", p.cpu))
                        .foregroundStyle(by: .value("VM", p.vm))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: 0...100)
                .chartXAxisLabel("minutes ago")
                .frame(height: 180)
            }
        }
    }

    private var memoryChart: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Memory per VM").font(.headline)
            if running.isEmpty {
                Text("No VMs running.").foregroundStyle(.secondary).frame(height: 60)
            } else {
                Chart {
                    ForEach(running) { vm in
                        let used = min(vm.usage?.memUsedGib ?? 0, vm.memoryGib)
                        BarMark(x: .value("GB", used), y: .value("VM", vm.name))
                            .foregroundStyle(Color.accentColor)
                        BarMark(x: .value("GB", max(vm.memoryGib - used, 0)), y: .value("VM", vm.name))
                            .foregroundStyle(Color.secondary.opacity(0.25))
                            .annotation(position: .trailing) {
                                Text(String(format: "%.1f / %.1f GB", vm.usage?.memUsedGib ?? 0, vm.memoryGib))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(height: CGFloat(40 * running.count + 20))
            }
            Text("Light bar: memory given to the VM. Dark bar: memory it's using.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
