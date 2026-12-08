import SwiftUI

/// Save points for a VM: take one, roll back to one, or delete old ones.
struct SnapshotsView: View {
    @EnvironmentObject var state: AppState
    @LocalState private var snapshots: [Snapshot] = []
    @LocalState private var label = ""
    @LocalState private var loading = false
    /// Set when shown inside the main window for one VM: no picker, no window frame.
    var fixedVM: String? = nil

    private var vm: VM? {
        if let fixedVM { return state.vms.first { $0.name == fixedVM } }
        return state.vms.first { $0.name == state.focusVM } ?? state.vms.first
    }
    private var busy: Bool { vm.map { state.pending[$0.name] != nil } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if fixedVM == nil {
                HStack {
                    Picker("VM", selection: Binding(get: { vm?.name ?? "" }, set: { state.focusVM = $0 })) {
                        ForEach(state.vms) { Text($0.name).tag($0.name) }
                    }
                    .frame(width: 220)
                    Spacer()
                    if loading || busy { ProgressView().controlSize(.small) }
                }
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
                        .frame(maxWidth: .infinity, minHeight: fixedVM == nil ? 120 : 40)
                } else if fixedVM != nil {
                    // Inside the main window's scroll view: plain rows (a List would collapse there).
                    VStack(spacing: 0) {
                        ForEach(snapshots) { s in
                            row(vm, s).padding(.vertical, 6)
                            if s.id != snapshots.last?.id { Divider() }
                        }
                    }
                } else {
                    List(snapshots) { s in row(vm, s) }
                        .frame(minHeight: 220)
                }
            } else {
                Text("No VMs yet.").foregroundStyle(.secondary)
            }
        }
        .padding(fixedVM == nil ? 16 : 0)
        .frame(width: fixedVM == nil ? 520 : nil)
        .task(id: "\(vm?.name ?? "")|\(busy)|\(vm?.snapshots ?? 0)") { await reload() }
    }

    private func row(_ vm: VM, _ s: Snapshot) -> some View {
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

    private func reload() async {
        guard let vm else { return }
        loading = true
        snapshots = await state.loadSnapshots(vm.name)
        loading = false
    }
}
