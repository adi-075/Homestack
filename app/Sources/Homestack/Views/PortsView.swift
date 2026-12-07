import SwiftUI

/// Ports something listens on inside a VM; forward any of them to localhost on this Mac.
struct PortsView: View {
    @EnvironmentObject var state: AppState
    @LocalState private var ports: [PortInfo] = []
    @LocalState private var custom = ""
    @LocalState private var loading = false

    private var vm: VM? { state.vms.first { $0.name == state.focusVM } ?? state.vms.first(where: \.isRunning) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("VM", selection: Binding(get: { vm?.name ?? "" }, set: { state.focusVM = $0 })) {
                    ForEach(state.vms.filter(\.isRunning)) { Text($0.name).tag($0.name) }
                }
                .frame(width: 220)
                Spacer()
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
            }
            Text("Open a web app or database running in the VM from this Mac. Only this Mac can reach it "
                 + "(localhost), through the same secure SSH connection.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let vm {
                if ports.isEmpty {
                    Text(loading ? "Looking…" : "Nothing is listening yet. Start your app in the VM, then refresh.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    ForEach(ports.filter { $0.port != 22 }) { p in row(vm, p.port, p.process) }
                }
                HStack {
                    TextField("Other port", text: $custom).textFieldStyle(.roundedBorder).frame(width: 110)
                    Button("Forward") {
                        if let n = Int(custom), (1...65535).contains(n) { Task { await state.forward(vm, port: n) } }
                    }
                }
            } else {
                Text("Start a VM first.").foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 440)
        .task(id: vm?.name ?? "") { await reload() }
    }

    private func row(_ vm: VM, _ port: Int, _ process: String) -> some View {
        HStack {
            Text("\(port)").font(.body.monospacedDigit()).frame(width: 60, alignment: .leading)
            Text(process.isEmpty ? "—" : process).foregroundStyle(.secondary)
            Spacer()
            if state.isForwarding(vm.name, port) {
                Button("Stop") { state.stopForward(vm.name, port) }
            }
            Button(state.isForwarding(vm.name, port) ? "Open" : "Forward & open") {
                Task { await state.forward(vm, port: port) }
            }
        }
    }

    private func reload() async {
        guard let vm else { return }
        loading = true
        ports = await state.loadPorts(vm.name)
        loading = false
    }
}
