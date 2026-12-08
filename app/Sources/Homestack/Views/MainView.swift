import AppKit
import Charts
import SwiftUI

/// What the main window shows on the right.
enum MainSelection: Hashable {
    case vm(String)
    case host
    case omarchy
}

/// The Homestack window: your VMs on the left, the one you picked on the right.
/// The menu bar item stays for quick actions; this is where you manage things.
struct MainView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @LocalState private var selection: MainSelection?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            VStack(spacing: 0) {
                StatusStrip()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 780, minHeight: 500)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { Task { await state.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh")
                Button { open("create") } label: { Label("New VM", systemImage: "plus") }
                    .disabled(!state.isOnline)
                    .help("New VM")
            }
        }
        .onAppear {
            state.windowOpened()
            pickDefault()
        }
        .onDisappear { state.windowClosed() }
        .onChange(of: state.vms.map(\.name)) { _ in pickDefault() }
    }

    // MARK: sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Section("VMs") {
                ForEach(state.upcomingVMs, id: \.name) { item in
                    SidebarUpcomingRow(name: item.name, job: item.job)
                }
                ForEach(state.vms) { vm in
                    SidebarVMRow(vm: vm, job: state.pending[vm.name])
                        .tag(MainSelection.vm(vm.name))
                }
                if state.vms.isEmpty && state.upcomingVMs.isEmpty {
                    Text(state.isOnline ? "No VMs yet" : "Connecting…").foregroundStyle(.secondary)
                }
            }
            Section(state.isHost ? "This Mac" : "Host Mac") {
                Label("Storage & memory", systemImage: "internaldrive")
                    .tag(MainSelection.host)
            }
            Section("More") {
                Label("Omarchy (in UTM)", systemImage: "sparkles")
                    .tag(MainSelection.omarchy)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { open("create") } label: { Label("New VM", systemImage: "plus") }
                    .buttonStyle(.borderless)
                    .disabled(!state.isOnline)
                Spacer()
                Circle().fill(state.isOnline ? Color.green : Color.orange).frame(width: 7, height: 7)
                    .help(state.isOnline ? "Connected" : "Not connected")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: detail

    @ViewBuilder
    private var detail: some View {
        if !state.isConfigured {
            Placeholder(symbol: "sparkles", title: "Let's set up Homestack",
                        text: "Run VMs on this Mac, or on another Mac you own. About 5 minutes.") {
                Button("Start the guided tour") { open("tour") }.buttonStyle(.borderedProminent)
            }
        } else {
            switch selection {
            case .vm(let name)?:
                if let vm = state.vms.first(where: { $0.name == name }) {
                    VMDetailView(vm: vm, job: state.pending[name]).id(name)
                } else {
                    Placeholder(symbol: "shippingbox", title: "Pick a VM", text: "") { EmptyView() }
                }
            case .host?:
                HostView()
            case .omarchy?:
                OmarchyView(setup: state.omarchy)
            case nil:
                Placeholder(symbol: "shippingbox", title: state.isOnline ? "No VMs yet" : "Connecting…",
                            text: state.isOnline ? "Make one in about a minute." : "") {
                    if state.isOnline {
                        Button("New VM") { open("create") }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }

    /// Keep a VM picked: the first one when nothing is, and a neighbour when the picked one is deleted.
    private func pickDefault() {
        if case .vm(let name)? = selection, state.vms.contains(where: { $0.name == name }) { return }
        if selection == .host || selection == .omarchy { return }
        selection = state.vms.first.map { .vm($0.name) }
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - sidebar rows

private struct SidebarVMRow: View {
    @EnvironmentObject var state: AppState
    let vm: VM
    let job: Job?

    var body: some View {
        HStack(spacing: 8) {
            DistroBadge(distro: state.distro(for: vm), desktop: vm.isDesktop, dimmed: !vm.isRunning, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(vm.name).lineLimit(1)
                Text(job.map { $0.step ?? ($0.action.capitalized + "…") } ?? vm.status)
                    .font(.caption).foregroundStyle(job != nil ? Color.blue : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if job != nil {
                ProgressView().controlSize(.small)
            } else {
                Circle().fill(vm.isRunning ? Color.green : Color.secondary.opacity(0.4)).frame(width: 7, height: 7)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SidebarUpcomingRow: View {
    let name: String
    let job: Job

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1)
                Text(job.step ?? (job.action == "import" ? "Importing…" : "Creating…"))
                    .font(.caption).foregroundStyle(.blue).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - messages

/// Errors and "working on it" notes, pinned above the detail view.
private struct StatusStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if state.busy != nil || state.jobFailure != nil || state.lastError != nil || state.update != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let busy = state.busy {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(busy).font(.caption).foregroundStyle(.secondary)
                    }
                }
                JobFailureBanner()
                UpdateBanner()
                if let err = state.lastError {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.caption).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { state.lastError = nil } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Dismiss")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04))
        }
    }
}

private struct Placeholder<Actions: View>: View {
    let symbol: String
    let title: String
    let text: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            if !text.isEmpty { Text(text).foregroundStyle(.secondary) }
            actions()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - one VM

struct VMDetailView: View {
    @EnvironmentObject var state: AppState
    let vm: VM
    let job: Job?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                actions
                if let job { progress(job) }
                if vm.managed == false {
                    Label("Not made by Homestack: shells and screens won't open. Delete it and use New VM.",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                activity
                network
                if vm.isRunning {
                    GroupBox("Open ports") { PortsView(fixedVM: vm.name).padding(6) }
                }
                GroupBox("Snapshots") { SnapshotsView(fixedVM: vm.name).padding(6) }
            }
            .padding(20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            DistroBadge(distro: state.distro(for: vm), desktop: vm.isDesktop, dimmed: !vm.isRunning, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(vm.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                    StatusChip(status: job.map { $0.action.capitalized + "…" } ?? vm.status, busy: job != nil)
                    if vm.needsReboot == true {
                        Label("Restart to finish updates", systemImage: "arrow.clockwise.circle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Text("\(state.distro(for: vm)?.name ?? "Linux") \(vm.isDesktop ? "desktop" : "server") · "
                     + "\(vm.cpus) CPU · \(vm.memoryGib.gb) memory · \(vm.diskGib.gb) disk · \(vm.engineLabel)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VMMoreMenu(vm: vm, job: job)
        }
    }

    /// A QEMU VM's own screen can be watched while it boots; desktops open once they're running.
    private var screenAvailable: Bool {
        (vm.isDesktop && vm.isRunning) || (vm.engine == "qemu" && (vm.isRunning || job != nil))
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if screenAvailable {
                Button { openScreen() } label: { Label("Open Screen", systemImage: "display") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Open the VM's screen (⌘↩)")
            }
            if vm.isRunning {
                Button { state.connect(to: vm) } label: { Label("Terminal", systemImage: "terminal") }
                    .help("Open a shell in \(state.connectApp.label)")
                Button { Task { await state.stop(vm) } } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(job != nil)
            } else {
                Button { Task { await state.start(vm) } } label: {
                    Label(vm.isDesktop ? "Start & Open Screen" : "Start", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(job != nil)
            }
            if state.isHost, vm.folder != nil {
                Button { state.showInFinder(vm) } label: { Label("Show in Finder", systemImage: "folder") }
            }
        }
        .controlSize(.large)
    }

    private func openScreen() {
        Task {
            if vm.isDesktop && vm.isRunning {
                await state.openDesktop(vm)
            } else {
                await state.openConsole(vm)
            }
        }
    }

    private func progress(_ job: Job) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text([job.step ?? (job.state == "queued" ? "Waiting to start" : job.action.capitalized + "…"), job.elapsed]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(.callout).foregroundStyle(.blue)
        }
    }

    // MARK: activity

    private struct Point: Identifiable {
        let minute: Int
        let cpu: Double
        var id: Int { minute }
    }

    private var activity: some View {
        GroupBox("Activity") {
            if vm.isRunning, let u = vm.usage {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 24) {
                        stat("CPU now", "\(Int(u.cpuPct ?? 0))%")
                        stat("CPU average", "\(Int(u.cpuAvg ?? 0))%")
                        stat("Memory used", u.memUsedGib.map { String(format: "%.1f", $0) + " of " + vm.memoryGib.gb } ?? "–")
                        stat("Connected", "\(u.sessions)")
                        Spacer(minLength: 0)
                    }
                    if u.history.count > 1 {
                        let pts = u.history.enumerated().map { Point(minute: $0.offset - u.history.count + 1, cpu: $0.element) }
                        Chart(pts) { p in
                            AreaMark(x: .value("Minutes ago", p.minute), y: .value("CPU %", p.cpu))
                                .foregroundStyle(Color.accentColor.opacity(0.15))
                                .interpolationMethod(.monotone)
                            LineMark(x: .value("Minutes ago", p.minute), y: .value("CPU %", p.cpu))
                                .foregroundStyle(Color.accentColor)
                                .interpolationMethod(.monotone)
                        }
                        .chartYScale(domain: 0...100)
                        .chartXAxisLabel("minutes ago")
                        .frame(height: 120)
                    } else {
                        Text("The CPU graph fills in over the next minutes (one reading per minute).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(6)
            } else {
                Text(vm.isRunning ? "Reading…" : "Stopped. Start it to see live use.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium).monospacedDigit())
        }
    }

    // MARK: network

    private var network: some View {
        GroupBox("Network") {
            VStack(alignment: .leading, spacing: 10) {
                row("Shell") {
                    Text(Connect.command(vm)).font(.callout.monospaced()).textSelection(.enabled).lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Copy") { Connect.copyCommand(vm) }
                }
                row("Hostname") {
                    Text(vm.hostname ?? "lima-\(vm.name)").font(.callout.monospaced()).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("Change…") { state.changeHostname(vm) }
                        .disabled(!vm.isRunning || job != nil)
                }
                row("Network") {
                    Text(networkText).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .padding(6)
        }
    }

    private var networkText: String {
        var s = vm.isShared
            ? "Shared: other shared-network VMs reach it at lima-\(vm.name).internal."
            : "Private: only you reach it, through Homestack's SSH connection."
        if state.limits?.blockLan == true { s += " Your home network is blocked from inside the VM." }
        return s
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.callout).foregroundStyle(.secondary).frame(width: 74, alignment: .leading)
            content()
        }
    }
}

// MARK: - the Mac that runs the VMs

struct HostView: View {
    @EnvironmentObject var state: AppState

    private var cleaning: Job? { state.pending[""] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(state.isHost ? "This Mac" : "Host Mac").font(.title2.weight(.semibold))
                cards
                storageBox
            }
            .padding(20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            while !Task.isCancelled {
                await state.loadStorage()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    private var cards: some View {
        let h = state.hostInfo
        let lim = state.limits
        return HStack(spacing: 12) {
            card("Memory for VMs", value: h.map { String(format: "%.1f GB", $0.runningMemoryGib) } ?? "–",
                 detail: lim.map { String(format: "of %.1f GB budget", $0.totalMemoryGib) } ?? "",
                 fraction: (h?.runningMemoryGib ?? 0) / max(lim?.totalMemoryGib ?? 1, 0.5), symbol: "memorychip")
            card("Free disk", value: h.map { String(format: "%.0f GB", $0.freeDiskGib) } ?? "–",
                 detail: "on the Mac that runs the VMs", fraction: nil, symbol: "internaldrive")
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

    private var storageBox: some View {
        GroupBox("Storage") {
            VStack(alignment: .leading, spacing: 8) {
                if let s = state.storage {
                    ForEach(s.vms, id: \.name) { v in
                        line(v.name, v.gib, note: v.snapshotsGib > 0.01 ? String(format: "+ %.1f GB snapshots", v.snapshotsGib) : nil)
                    }
                    if !s.vms.isEmpty { Divider() }
                    line("Downloaded distro images", s.downloadsGib, note: "kept so new VMs start faster")
                    line("Exported .hsvm files", s.exportsGib, note: nil)
                    line("Leftovers from imports", s.leftoversGib, note: nil)
                    Divider()
                    HStack {
                        if let job = cleaning {
                            ProgressView().controlSize(.small)
                            Text(job.step ?? "Cleaning up…").font(.callout).foregroundStyle(.blue)
                        } else if let freed = state.cleanResult {
                            Label(String(format: "Freed %.1f GB.", freed), systemImage: "checkmark.circle.fill")
                                .font(.callout).foregroundStyle(.green)
                        } else {
                            Text("Free up space without touching your VMs or snapshots.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(s.cleanableGib >= 0.05 ? String(format: "Free Up %.1f GB", s.cleanableGib) : "Nothing to Free") {
                            Task { await state.cleanStorage() }
                        }
                        .disabled(s.cleanableGib < 0.05 || cleaning != nil || !state.isOnline)
                    }
                } else {
                    Text("Measuring…").foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    private func line(_ title: String, _ gib: Double, note: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Text(String(format: "%.1f GB", gib)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}

// MARK: - Omarchy, handed off to UTM

struct OmarchyView: View {
    @ObservedObject var setup: OmarchySetup
    @LocalState private var utmInstalled = OmarchySetup.utmInstalled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Omarchy").font(.title2.weight(.semibold))
                        Text("Arch Linux with Hyprland, by DHH. Runs in UTM.").foregroundStyle(.secondary)
                    }
                }
                Text("Omarchy needs real 3D graphics. UTM, a free VM app, draws the VM with your Mac's GPU, which "
                     + "Homestack's streamed screens can't. Homestack downloads Omarchy's official installer, checks it "
                     + "against Omarchy's published checksum, then makes and starts the VM in UTM. After that it's a UTM VM.")
                    .fixedSize(horizontal: false, vertical: true)

                if !OmarchySetup.macIsBigEnough {
                    Label("Needs a Mac with 16 GB+ memory and 8+ cores, newer than a plain M1.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            step(1, done: utmInstalled, "Install UTM (free)") {
                                if !utmInstalled {
                                    Button("Get UTM") { NSWorkspace.shared.open(URL(string: "https://mac.getutm.app")!) }
                                    Button("I installed it") { utmInstalled = OmarchySetup.utmInstalled }
                                }
                            }
                            step(2, done: false, "For smooth graphics: UTM → Settings → Display → Renderer Backend → "
                                 + "Apple Core OpenGL") { EmptyView() }
                            step(3, done: isDone, "Set up Omarchy (about 4 GB download, once)") {
                                Button("Set Up Omarchy") { Task { await setup.run() } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(!utmInstalled || setup.isWorking)
                            }
                        }
                        .padding(6)
                    }
                    status
                }

                Text("Want one click instead? Omarchy's own Try Omarchy app for Mac works too.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open Try Omarchy's page") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/omacom/try-omarchy/releases/latest")!)
                }
                .buttonStyle(.link)
            }
            .padding(20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear { utmInstalled = OmarchySetup.utmInstalled }
    }

    private var isDone: Bool { if case .done = setup.phase { return true } else { return false } }

    @ViewBuilder
    private var status: some View {
        switch setup.phase {
        case .idle:
            EmptyView()
        case .working(let text, let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(text).foregroundStyle(.blue)
                }
                if let progress { ProgressView(value: progress).frame(maxWidth: 360) }
            }
        case .done(let name):
            VStack(alignment: .leading, spacing: 6) {
                Label("\(name) is starting in UTM.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Follow Omarchy's installer in UTM's window (about 5 minutes). When it's done, shut the VM down, "
                     + "remove the installer in UTM (the VM's CD/DVD drive → Clear), then start it again. "
                     + "The installer stays in your Downloads folder; delete it when you're done.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .failed(let why):
            Label(why, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    private func step<Actions: View>(_ n: Int, done: Bool, _ text: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .foregroundStyle(done ? Color.green : Color.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
    }
}
