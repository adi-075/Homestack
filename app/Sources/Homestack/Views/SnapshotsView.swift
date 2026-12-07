import SwiftUI

/// Save points for a VM: take one, roll back to one, or delete old ones.
struct SnapshotsView: View {
    @EnvironmentObject var state: AppState
    @LocalState private var snapshots: [Snapshot] = []
    @LocalState private var label = ""
    @LocalState private var loading = false

    private var vm: VM? { state.vms.first { $0.name == state.focusVM } ?? state.vms.first }
    private var busy: Bool { vm.map { state.pending[$0.name] != nil } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("VM", selection: Binding(get: { vm?.name ?? "" }, set: { state.focusVM = $0 })) {
                    ForEach(state.vms) { Text($0.name).tag($0.name) }
                }
                .frame(width: 220)
                Spacer()
                if loading || busy { ProgressView().controlSize(.small) }
            }
            if let vm {
                HStack {
                    TextField("Label, e.g. before upgrading Postgres", text: $label)
                        .textFieldStyle(.roundedBorder)
                    Button("Take snapshot") {
                        Task {
                            await state.takeSnapshot(vm, label: label)
                            label = ""
                        }
                    }
                    .disabled(busy)
                }
                Text("Snapshots save the VM's whole disk. A running VM restarts for a moment while it's saved. "
                     + "On APFS they take almost no space until the VM changes.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if snapshots.isEmpty {
                    Text(loading ? "Loading…" : "No snapshots yet.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    List(snapshots) { s in
                        HStack {
                            Image(systemName: s.auto ? "clock.arrow.circlepath" : "camera")
                                .foregroundStyle(s.auto ? Color.secondary : Color.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.label).lineLimit(1)
                                Text(s.date.formatted(date: .abbreviated, time: .shortened)
                                     + String(format: " · %.1f GB", s.sizeGib) + (s.auto ? " · automatic" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") { Task { await state.restoreSnapshot(vm.name, s); await reload() } }
                                .disabled(busy)
                            Button { Task { await state.deleteSnapshot(vm.name, s); await reload() } } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .disabled(busy)
                        }
                    }
                    .frame(minHeight: 220)
                }
            } else {
                Text("No VMs yet.").foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 520)
        .task(id: "\(vm?.name ?? "")|\(busy)|\(vm?.snapshots ?? 0)") { await reload() }
    }

    private func reload() async {
        guard let vm else { return }
        loading = true
        snapshots = await state.loadSnapshots(vm.name)
        loading = false
    }
}
