import AppKit
import Combine
import Foundation
import Network
import ServiceManagement
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    // MARK: settings (non-secret; secrets live in the Keychain)
    @AppStorage("mode") var modeRaw: String = ConnectionMode.home.rawValue
    @AppStorage("paired") var paired: Bool = false
    @AppStorage("lanHost") var lanHost: String = ""          // e.g. My-Mac.local
    @AppStorage("miniHostKey") var miniHostKey: String = ""  // pinned from the pairing code
    @AppStorage("wgServerPub") var wgServerPub: String = ""
    @AppStorage("wgPort") var wgPort: Int = 51820
    @AppStorage("wgEndpoint") var wgEndpoint: String = ""    // home IP or router name
    @AppStorage("tailscaleHost") var tailscaleHost: String = ""
    @AppStorage("customHost") var customHost: String = ""
    @AppStorage("remotePort") var remotePort: Int = 7878
    @AppStorage("localPort") var localPort: Int = 17878
    @AppStorage("connectApp") var connectAppRaw: String = ConnectApp.terminal.rawValue

    // MARK: live state
    @Published var vms: [VM] = []
    @Published var limits: Limits?
    @Published var schedules: [Schedule] = []
    @Published var pending: [String: Job] = [:]  // vm name -> running job
    @Published var lastError: String?
    @Published var jobFailure: String?  // stays until you dismiss it, unlike lastError
    @Published var agentVersion: String?
    @Published var update: UpdateChecker.Status?  // set when GitHub has changes this build doesn't
    @AppStorage("autoCheckUpdates") var autoCheckUpdates: Bool = true
    var updateLoop: Task<Void, Never>?
    var lastUpdateCheck: Date?
    @Published var route: String = ""            // human text: "home network" / "WireGuard" ...
    @Published var hasToken: Bool = Keychain.readToken() != nil

    let tunnel = TunnelManager()
    let omarchy = OmarchySetup()  // the hand-off to UTM; kept here so its progress survives the window

    /// Do the VMs run on this Mac? Then the app talks to the agent directly (no SSH tunnel,
    /// no pairing), using the host token from the Keychain. Re-checked when the menu opens,
    /// so it switches on right after the same-Mac setup finishes.
    @Published private(set) var isHost = AppState.hostInstalled
    static var hostInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/dev.homestack.agent.plist")
    }

    func recheckHost() {
        let now = Self.hostInstalled
        if now != isHost { isHost = now }
    }
    @Published var hostReachable = false
    @Published var hostInfo: HostInfo?
    private var homeCheck: (host: String, home: Bool, at: Date)?
    @Published var focusVM: String?              // VM picked for the Snapshots / Ports windows
    @Published private(set) var windowVisible = false  // the main Homestack window
    @Published var storage: StorageInfo?
    @Published var busy: String?                 // e.g. "Uploading web1.hsvm…"
    var forwards: [String: Process] = [:]        // "vm:port" -> ssh -L process
    var forwardPorts: [String: Int] = [:]        // "vm:port" -> local port on this Mac

    private var menuVisible = false
    private var pollTask: Task<Void, Never>?
    private var idleCloseTask: Task<Void, Never>?
    private var tunnelWatch: AnyCancellable?
    private var termSource: DispatchSourceSignal?
    private let pathMonitor = NWPathMonitor()
    private var lastPathSignature = ""

    /// Close the SSH tunnel after this long with the menu closed (saves battery).
    private let idleClose: UInt64 = 5 * 60

    var mode: ConnectionMode {
        get {
            let m = ConnectionMode(rawValue: modeRaw) ?? .home
            return m.isAvailable ? m : .home
        }
        set { modeRaw = newValue.rawValue }
    }

    var connectApp: ConnectApp {
        get { ConnectApp(rawValue: connectAppRaw) ?? .terminal }
        set { connectAppRaw = newValue.rawValue }
    }

    var isConfigured: Bool {
        if isHost { return Keychain.readHostToken() != nil }
        guard hasToken else { return false }
        switch mode {
        case .home: return TunnelManager.isSafeHost(lanHost)
        case .wireguard: return TunnelManager.isSafeHost(lanHost) && WireGuardKeys.isValidKey(wgServerPub)
        case .tailscale: return TunnelManager.isSafeHost(tailscaleHost)
        case .custom: return TunnelManager.isSafeHost(customHost)
        }
    }

    var isOnline: Bool { isHost ? hostReachable : tunnel.state == .up }
    var runningMemory: Double { vms.filter(\.isRunning).reduce(0) { $0 + $1.memoryGib } }

    var client: APIClient? {
        if isHost {
            guard let token = Keychain.readHostToken() else { return nil }
            return APIClient(localPort: remotePort, token: token)  // the agent itself, on this Mac
        }
        guard let token = Keychain.readToken() else { return nil }
        return APIClient(localPort: localPort, token: token)
    }

    init() {
        tunnelWatch = tunnel.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // On the host Mac the host menu should survive restarts: turn on "open at login"
        // once. You can turn it off later; we never turn it back on.
        if isHost && !UserDefaults.standard.bool(forKey: "hostLoginItemSet") {
            try? SMAppService.mainApp.register()
            UserDefaults.standard.set(true, forKey: "hostLoginItemSet")
        }
        // Wi-Fi changes, sleep/wake, hotspot... drop the old tunnel and pick a new route.
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)|" + path.availableInterfaces.map(\.name).joined(separator: ",")
            Task { @MainActor in self?.networkChanged(signature: sig) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "homestack.path"))
        // Don't leave ssh processes behind when Homestack quits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { _ in
            ChildProcesses.shared.terminateAll()
        }
        // `pkill`, logout and updates send SIGTERM, which skips willTerminate. Clean up then too.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler {
            ChildProcesses.shared.terminateAll()
            exit(0)
        }
        term.resume()
        termSource = term
        startUpdateChecks()
    }

    // MARK: menu lifecycle (work only while you're looking)

    func menuOpened() {
        recheckHost()
        menuVisible = true
        idleCloseTask?.cancel()
        if !isHost { ensureConnected() }
        if autoCheckUpdates, (lastUpdateCheck.map { -$0.timeIntervalSinceNow > 3600 } ?? true) {
            Task { await checkForUpdates() }
        }
        startPolling()
    }

    func menuClosed() {
        menuVisible = false
        scheduleIdleClose()
    }

    /// The main window works like the menu: live while it's open, quiet when it's closed.
    /// It also gives Homestack a Dock icon and app menu while it's open.
    func windowOpened() {
        guard !windowVisible else { return }
        windowVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        recheckHost()
        idleCloseTask?.cancel()
        if !isHost { ensureConnected() }
        startPolling()
    }

    func windowClosed() {
        guard windowVisible else { return }
        windowVisible = false
        NSApp.setActivationPolicy(.accessory)
        scheduleIdleClose()
    }

    private var isLooking: Bool { menuVisible || windowVisible }

    private func scheduleIdleClose() {
        idleCloseTask?.cancel()
        idleCloseTask = Task { [weak self, idleClose] in
            try? await Task.sleep(nanoseconds: idleClose * 1_000_000_000)
            guard let self, !Task.isCancelled, !self.menuVisible, !self.windowVisible, self.pending.isEmpty,
                  self.forwards.values.allSatisfy({ !$0.isRunning }) else { return }
            self.tunnel.stop()
        }
    }

    private func networkChanged(signature: String) {
        defer { lastPathSignature = signature }
        guard !lastPathSignature.isEmpty, signature != lastPathSignature else { return }
        guard tunnel.isActive || isLooking else { return }
        tunnel.stop()
        if isLooking || !pending.isEmpty { ensureConnected() }
    }

    // MARK: routing

    /// Whether the host Mac answered on the home network, checked at most once a minute
    /// (each check can take a second when you're away from home).
    private func atHome() async -> Bool {
        if let c = homeCheck, -c.at.timeIntervalSinceNow < 60, c.host == lanHost { return c.home }
        var home = false
        if TunnelManager.isSafeHost(lanHost) {
            home = await Reach.canConnect(host: lanHost, port: 22, timeout: 1.0)
        }
        homeCheck = (lanHost, home, Date())
        return home
    }

    /// Picks how to reach the host Mac right now. WireGuard mode goes direct when you're home.
    func resolveJump() async -> SSHConfig.Jump? {
        let key = miniHostKey.isEmpty ? nil : miniHostKey
        switch mode {
        case .home:
            route = "home network"
            return SSHConfig.Jump(hostName: lanHost, hostKey: key)
        case .wireguard:
            if await atHome() {
                route = "home network"
                return SSHConfig.Jump(hostName: lanHost, hostKey: key)
            }
            route = "WireGuard"
            return SSHConfig.Jump(hostName: "10.66.0.1", hostKey: key)
        case .tailscale:
            // At home, go straight over the local network; anywhere else, through Tailscale.
            if await atHome() {
                route = "home network"
                return SSHConfig.Jump(hostName: lanHost, hostKey: key)
            }
            route = "Tailscale"
            return SSHConfig.Jump(hostName: tailscaleHost, hostKey: key)
        case .custom:
            route = customHost
            return nil
        }
    }

    /// Rewrites Homestack's own ssh_config for the current route. Returns the jump info used.
    @discardableResult
    func updateSSHConfig() async -> SSHConfig.Jump? {
        if isHost {  // VMs on this Mac: connect straight to 127.0.0.1, no jump host
            route = "this Mac"
            SSHConfig.write(vms: vms, jump: nil, customHost: nil, local: true)
            return nil
        }
        let jump = await resolveJump()
        SSHConfig.write(vms: vms, jump: jump, customHost: mode == .custom ? customHost : nil)
        return jump
    }

    func ensureConnected() {
        guard isConfigured else {
            lastError = paired ? "Finish setup in Settings." : nil
            return
        }
        guard !tunnel.isActive else { return }
        Task {
            await updateSSHConfig()
            if mode == .custom {
                tunnel.start(destination: customHost, configFile: nil, localPort: localPort, remotePort: remotePort)
            } else {
                tunnel.start(destination: SSHConfig.jumpAlias, configFile: SSHConfig.managedFile,
                             localPort: localPort, remotePort: remotePort)
            }
        }
    }

    func disconnect() {
        pollTask?.cancel()
        tunnel.stop()
        vms = []
    }

    /// Advanced/custom setups: paste a token made by `homestack-agent init`.
    func saveToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        Keychain.saveToken(t)
        hasToken = true
        tunnel.stop()
    }

    // MARK: polling

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while let self, !Task.isCancelled {
                // While jobs run, check just the jobs every 2 s and do a full refresh every 6 s,
                // so a long create doesn't flood the agent (it rate-limits to protect itself).
                if self.pending.isEmpty || tick % 3 == 0 {
                    await self.refresh()
                } else if let client = self.client {
                    await self.updatePending(client)
                    if self.pending.isEmpty { await self.refresh() }  // a job just finished
                }
                tick += 1
                // Fast while jobs run, every 5 s with the window open (live CPU), 10 s with only the
                // menu open, stop otherwise.
                if !self.pending.isEmpty {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                } else if self.isLooking {
                    let wait: UInt64 = !self.isOnline ? 1 : (self.windowVisible ? 5 : 10)
                    try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                } else {
                    self.scheduleIdleClose()
                    return
                }
            }
        }
    }

    func refresh() async {
        guard let client, isHost || tunnel.isActive else {
            if isHost { lastError = "Homestack isn't set up for this Mac's menu yet. Run: ./host/install.sh --repair" }
            return
        }
        do {
            if !isOnline {
                let h = try await client.health()
                agentVersion = h.version
                if isHost { hostReachable = true } else { tunnel.markUp() }
            }
            // Ask for everything at once: over a tunnel to another Mac, one round trip instead of five.
            // Distros, engines and limits: load until we have them (a failed try is retried next refresh).
            if limits == nil { limits = try await client.limits() }  // once; retried until it works
            async let vmsReq = client.vms()
            async let schedulesReq = client.schedules()
            async let hostReq = client.host()
            async let jobsReq = client.jobs()
            // Only publish real changes: every assignment redraws the menu and the window.
            let newVMs = try await vmsReq
            if newVMs != vms { vms = newVMs }
            let newSchedules = try await schedulesReq
            if newSchedules != schedules { schedules = newSchedules }
            let newHost = try await hostReq
            if newHost != hostInfo { hostInfo = newHost }
            adoptRunningJobs((try? await jobsReq) ?? [])
            if !isHost { await updateSSHConfig() }
            await updatePending(client)
            lastError = nil
        } catch let e as APIError {
            if !e.isThrottled { lastError = e.message }  // throttled: quietly retry on the next tick
        } catch {
            if isHost {
                hostReachable = false
                lastError = "The Homestack agent on this Mac isn't answering. Try Restart agent."
                return
            }
            if case .failed(let msg) = tunnel.state {
                lastError = hint(for: msg)
            }
            homeCheck = nil  // the network may have changed: check the route again next time
            // While connecting, stay quiet.
        }
    }

    /// Turns ssh errors into plain advice.
    private func hint(for sshError: String) -> String {
        let e = sshError.lowercased()
        if e.contains("host key verification failed") || e.contains("remote host identification has changed") {
            return "The host Mac's identity didn't match. If you reinstalled it, run the guided tour again."
        }
        if e.contains("permission denied") {
            return "The host Mac refused your key. Run the guided tour again to re-pair."
        }
        if mode == .wireguard && (e.contains("timed out") || e.contains("no route") || e.contains("unreachable")) {
            return "Can't reach home. Is WireGuard on (menu bar), and is your home address in Settings right?"
        }
        if e.contains("could not resolve") {
            return "Can't find the host Mac by name. Check Settings."
        }
        return "Can't reach the host Mac (\(sshError)). Retrying…"
    }

    func updatePending(_ client: APIClient) async {
        for (name, job) in pending {
            let j: Job
            do {
                j = try await client.job(job.id)
            } catch let e as APIError where e.status == 404 {
                // The agent restarted (an update, or the Mac woke up) and forgot this job.
                // Stop showing "Starting…"; the VM list already shows its real state.
                pending[name] = nil
                continue
            } catch {
                continue  // offline or busy: try again next tick
            }
            if j.isFinished {
                pending[name] = nil
                if j.state == "failed" {
                    let why = j.error ?? "unknown error"
                    if j.action == "create" {
                        jobFailure = "Couldn't create \(name), so Homestack removed it. Reason: \(why)"
                    } else if name.isEmpty {
                        jobFailure = "\(j.action.capitalized) failed: \(why)"
                    } else {
                        jobFailure = "\(j.action.capitalized) \(name) failed: \(why)"
                    }
                }
                if j.action == "clean" {
                    if j.state == "done" { lastError = nil; cleanResult = j.result?.freedGib }
                    Task { await loadStorage() }
                }
                if j.action == "delete" && j.state == "done" { SSHConfig.forgetHostKey(alias: "hs-\(name)") }
                // A new desktop VM is ready, or one you started is up: open its screen right away.
                let opened = j.action == "start" && openAfterStart.remove(name) != nil
                if (j.action == "create" || opened) && j.state == "done",
                   let vm = vms.first(where: { $0.name == name }), vm.isDesktop {
                    Task { await openDesktop(vm) }
                }
            } else {
                pending[name] = j
            }
        }
    }

    /// Pick up jobs the agent is running that this app isn't tracking, e.g. after Homestack was
    /// relaunched mid-create. Otherwise the VM would look ready while it's still being set up.
    func adoptRunningJobs(_ jobs: [Job]) {
        for j in jobs where !j.isFinished && pending[j.vm] == nil {
            pending[j.vm] = j
        }
    }

    func run(_ vm: String, _ op: (APIClient) async throws -> Job) async {
        guard let client else { return }
        do {
            let job = try await op(client)
            pending[vm] = job
            lastError = nil
            startPolling()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: actions

    /// Desktop VMs started from Homestack open their screen as soon as they're up.
    private var openAfterStart: Set<String> = []

    func start(_ vm: VM) async {
        if vm.isDesktop { openAfterStart.insert(vm.name) }
        await run(vm.name) { try await $0.start(vm.name) }
        if pending[vm.name] == nil { openAfterStart.remove(vm.name) }  // didn't start
    }

    /// VMs being made that don't exist yet (Kali downloads first, imports unpack first), so they
    /// show from the first second instead of looking idle.
    var upcomingVMs: [(name: String, job: Job)] {
        let have = Set(vms.map(\.name))
        return pending
            .filter { !$0.key.isEmpty && !have.contains($0.key) && ["create", "import"].contains($0.value.action)
                && !$0.value.isFinished }
            .map { (name: $0.key, job: $0.value) }
            .sorted { $0.name < $1.name }
    }

    /// Install updates inside a VM. reboot: restart it afterwards if the update needs it.
    func update(_ vm: VM, reboot: Bool) async { await run(vm.name) { try await $0.update(vm.name, reboot: reboot) } }

    func updateAll(reboot: Bool) async {
        guard let client else { return }
        do {
            for j in try await client.updateAll(reboot: reboot) { pending[j.vm] = j }
            startPolling()
        } catch { lastError = error.localizedDescription }
    }

    var distros: [DistroInfo] { limits?.distros ?? Distros.fallback }

    func distro(for vm: VM) -> DistroInfo? { distros.first { $0.id == (vm.distro ?? "ubuntu") } }

    /// The app and the host Mac should run the same Homestack version.
    var versionMismatch: String? {
        guard let agent = agentVersion,
              let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              agent != app else { return nil }
        let a = agent.split(separator: ".").compactMap { Int($0) }
        let b = app.split(separator: ".").compactMap { Int($0) }
        if a.lexicographicallyPrecedes(b) {
            return "Host Mac is on v\(agent), this app is v\(app). On the host Mac run: ./host/install.sh --update"
        }
        return "This app (v\(app)) is older than the host Mac (v\(agent)). Run ./update.sh on this Mac."
    }
    func stop(_ vm: VM) async {
        closeDesktop(vm.name)
        await run(vm.name) { try await $0.stop(vm.name) }
    }

    func delete(_ vm: VM) async {
        let alert = NSAlert()
        alert.messageText = "Delete \(vm.name)?"
        alert.informativeText = "The VM and its disk are removed for good. This can't be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        closeDesktop(vm.name)
        await run(vm.name) { try await $0.delete(vm.name) }
    }

    func toggleKeepAwake(_ vm: VM) async {
        guard let client else { return }
        do {
            try await client.setKeepAwake(vm.name, !(vm.keepAwake ?? false))
            await refresh()
        } catch { lastError = error.localizedDescription }
    }

    func create(_ req: CreateVMRequest) async throws {
        guard let client else { throw APIError(message: "Not connected.") }
        let job = try await client.createVM(req)
        pending[req.name] = job
        startPolling()
    }

    func addSchedule(_ req: ScheduleRequest) async throws {
        guard let client else { throw APIError(message: "Not connected.") }
        _ = try await client.addSchedule(req)
        schedules = try await client.schedules()
    }

    func deleteSchedule(_ s: Schedule) async {
        guard let client else { return }
        do {
            try await client.deleteSchedule(s.id)
            schedules = try await client.schedules()
        } catch { lastError = error.localizedDescription }
    }

    func connect(to vm: VM, with app: ConnectApp? = nil) {
        Task {
            await updateSSHConfig()  // so ProxyJump uses home Wi-Fi or WireGuard correctly
            let chosen = app ?? connectApp
            if chosen == .vscode && !SSHConfig.includeInstalled {
                lastError = "VS Code reads ~/.ssh/config. Turn on \"ssh hs-<name> everywhere\" in Settings first."
                return
            }
            Connect.open(vm, with: chosen, useOwnConfig: isHost || mode != .custom)
        }
    }

    // MARK: desktop VMs (macOS Screen Sharing through SSH)

    private var desktopTunnels: [String: Process] = [:]

    /// Opens a desktop VM in Screen Sharing. The VNC server only listens inside the VM;
    /// we reach it with an SSH port forward through the same jump host.
    /// Opens a desktop VM's screen: Remote Desktop when it can (FreeRDP logs in by itself and the
    /// desktop follows the window size; Windows App or Jump Desktop with the password copied), else
    /// macOS Screen Sharing (VNC). `useVNC` forces Screen Sharing.
    func openDesktop(_ vm: VM, useVNC: Bool = false) async {
        guard let client else { return }
        do {
            busy = "Opening \(vm.name)'s screen…"
            defer { busy = nil }
            let info = try await client.desktop(vm.name)
            if info.settingUp == true {
                lastError = "\(vm.name) is still being set up. Its screen opens by itself when it's ready."
                return
            }
            if info.ready == false {
                lastError = "\(vm.name)'s screen didn't come up. Try Stop, then Start. If it keeps happening, "
                    + "run ./host/install.sh --check."
                return
            }
            await updateSSHConfig()
            if !useVNC, info.rdp == true, let user = info.user, let rdpPort = info.rdpPort {
                if let bin = RDPClient.freerdpPath {
                    try await openWithFreeRDP(vm, bin: bin, user: user, password: info.vncPassword, remotePort: rdpPort)
                    return
                }
                if let app = RDPClient.rdpFileApp {
                    try await openWithRDPApp(vm, app: app, user: user, password: info.vncPassword, remotePort: rdpPort)
                    return
                }
            }
            let localPort = 15900 + max(0, vm.sshPort - 60100) % 100
            if desktopTunnels[vm.name]?.isRunning != true {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                var args: [String] = []
                if isHost || mode != .custom { args += ["-F", SSHConfig.managedFile.path] }
                args += ["-N", "-T", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
                         "-o", "ServerAliveInterval=20",
                         "-L", "127.0.0.1:\(localPort):127.0.0.1:\(info.vncPort)", "--", vm.hostAlias]
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try p.run()
                ChildProcesses.shared.add(p)
                desktopTunnels[vm.name] = p
            }
            var ready = false
            for _ in 0..<30 {
                if await Reach.canConnect(host: "127.0.0.1", port: UInt16(localPort), timeout: 0.5) { ready = true; break }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard ready else {
                closeDesktop(vm.name)
                lastError = "Couldn't connect to \(vm.name)'s screen. Check that this Mac can reach the host Mac, then try again."
                return
            }
            // Password is letters and digits only (checked on the host Mac).
            if let url = URL(string: "vnc://:\(info.vncPassword)@127.0.0.1:\(localPort)") {
                NSWorkspace.shared.open(url)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// An SSH tunnel from this Mac's 127.0.0.1:localPort to 127.0.0.1:remotePort inside the VM.
    private func vmTunnel(_ vm: VM, key: String, localPort: Int, remotePort: Int) async throws -> Bool {
        if desktopTunnels[key]?.isRunning != true {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            var args: [String] = []
            if isHost || mode != .custom { args += ["-F", SSHConfig.managedFile.path] }
            args += ["-N", "-T", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=20",
                     "-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)", "--", vm.hostAlias]
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            ChildProcesses.shared.add(p)
            desktopTunnels[key] = p
        }
        for _ in 0..<30 {
            if await Reach.canConnect(host: "127.0.0.1", port: UInt16(localPort), timeout: 0.5) { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        closeDesktop(key)
        return false
    }

    private func rdpLocalPort(_ vm: VM) -> Int { 13389 + max(0, vm.sshPort - 60100) % 100 }

    /// FreeRDP, logged in by Homestack. All arguments, the password included, go through a pipe
    /// (`/args-from:stdin`), so the password is never on the command line where `ps` could show it.
    /// (`/from-stdin` doesn't work here: it only reads a password when the server asks, and xrdp
    /// never asks, so its own login box appeared instead.)
    /// The certificate check is skipped because the connection already runs inside Homestack's
    /// SSH tunnel to the VM's 127.0.0.1, which is what proves who's on the other end.
    private func openWithFreeRDP(_ vm: VM, bin: String, user: String, password: String, remotePort: Int) async throws {
        let key = "rdp:\(vm.name)"
        let local = rdpLocalPort(vm)
        guard try await vmTunnel(vm, key: key, localPort: local, remotePort: remotePort) else {
            lastError = "Couldn't connect to \(vm.name)'s Remote Desktop. Trying Screen Sharing instead."
            await openDesktop(vm, useVNC: true)
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["/args-from:stdin"]
        let args = ["/v:127.0.0.1:\(local)", "/u:\(user)", "/p:\(password)", "/cert:ignore",
                    "/dynamic-resolution", "/gfx", "+clipboard", "+auto-reconnect", "/title:\(vm.name) · Homestack"]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.closeDesktop(key) }  // window closed: drop the tunnel too
        }
        try p.run()
        ChildProcesses.shared.add(p)
        input.fileHandleForWriting.write(Data((args.joined(separator: "\n") + "\n").utf8))
        try? input.fileHandleForWriting.close()
        // If FreeRDP quits right away (too old for /args-from, or it can't connect), don't leave you
        // with nothing: open the screen in Screen Sharing instead.
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        if !p.isRunning && p.terminationStatus != 0 {
            lastError = "FreeRDP couldn't open \(vm.name) (try: brew upgrade freerdp). Opened Screen Sharing instead."
            await openDesktop(vm, useVNC: true)
        }
    }

    /// Windows App or Jump Desktop: open a .rdp file (no password in it) and copy the password,
    /// which the app asks for once and can remember.
    private func openWithRDPApp(_ vm: VM, app: URL, user: String, password: String, remotePort: Int) async throws {
        let local = rdpLocalPort(vm)
        guard try await vmTunnel(vm, key: "rdp:\(vm.name)", localPort: local, remotePort: remotePort) else {
            await openDesktop(vm, useVNC: true)
            return
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(vm.name).rdp")
        try RDPClient.rdpFile(port: local, user: user).write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(password, forType: .string)
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        lastError = "\(vm.name)'s password is copied. Paste it when \(app.deletingPathExtension().lastPathComponent) asks."
    }

    /// Opens a QEMU VM's own screen in Screen Sharing: what a monitor plugged into it would show,
    /// from power-on (boot messages, login screen, any desktop). The screen is shared by QEMU on the
    /// host Mac's 127.0.0.1 only. On the same Mac it opens directly; from another Mac it goes through
    /// the jump tunnel, which only allows Homestack's screen ports.
    func openConsole(_ vm: VM) async {
        guard let client else { return }
        do {
            busy = "Opening \(vm.name)'s screen…"
            defer { busy = nil }
            let info = try await client.console(vm.name)
            var port = info.hostPort
            if !isHost {
                await updateSSHConfig()
                let key = "console:\(vm.name)"
                let local = 16900 + max(0, info.hostPort - 5910) % 100
                if desktopTunnels[key]?.isRunning != true {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
                    p.arguments = ["-F", SSHConfig.managedFile.path, "-N", "-T", "-o", "BatchMode=yes",
                                   "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=20",
                                   "-L", "127.0.0.1:\(local):127.0.0.1:\(info.hostPort)", "--", SSHConfig.jumpAlias]
                    p.standardOutput = FileHandle.nullDevice
                    p.standardError = FileHandle.nullDevice
                    try p.run()
                    ChildProcesses.shared.add(p)
                    desktopTunnels[key] = p
                }
                port = local
            }
            var ready = false
            for _ in 0..<30 {
                if await Reach.canConnect(host: "127.0.0.1", port: UInt16(port), timeout: 0.5) { ready = true; break }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard ready else {
                closeDesktop("console:\(vm.name)")
                lastError = "Couldn't connect to \(vm.name)'s screen. If you updated the host Mac just now, "
                    + "run ./update.sh there once more so the tunnel allows screens."
                return
            }
            let pw = info.password.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            if let url = URL(string: "vnc://:\(pw)@127.0.0.1:\(port)") {
                NSWorkspace.shared.open(url)
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func closeDesktop(_ name: String) {
        desktopTunnels[name]?.terminate()
        desktopTunnels[name] = nil
    }

    func closeAllDesktops() {
        desktopTunnels.values.forEach { $0.terminate() }
        desktopTunnels = [:]
    }

    // MARK: storage

    /// Space freed by the last clean-up, shown once in the Storage view.
    @Published var cleanResult: Double?

    func loadStorage() async {
        guard let client else { return }
        if let s = try? await client.storage(), s != storage { storage = s }
    }

    /// Frees cached downloads, old exports and import leftovers on the host Mac. VMs and
    /// snapshots are never touched. Runs as a job, like everything else that takes a while.
    func cleanStorage() async {
        guard let client else { return }
        let alert = NSAlert()
        alert.messageText = "Free up space?"
        alert.informativeText = "Removes downloaded distro images, exported .hsvm files and leftovers from "
            + "imports. Your VMs and snapshots aren't touched. The next new VM of a distro downloads its image again."
        alert.addButton(withTitle: "Free Up Space")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            cleanResult = nil
            pending[""] = try await client.cleanStorage()
            startPolling()
        } catch { lastError = error.localizedDescription }
    }

    // MARK: guided tour helpers

    struct Prepared {
        let sshPublicKey: String
        let tokenHash: String
        let wgPublicKey: String?
    }

    /// Makes the client Mac's keys and token (once). Nothing secret leaves this Mac.
    func prepareCredentials(for mode: ConnectionMode) throws -> Prepared {
        let pub = try Credentials.ensureSSHKey()
        let token = Credentials.ensureToken()
        hasToken = true
        let wg = mode == .wireguard ? WireGuardKeys.ensureKeyPair() : nil
        return Prepared(sshPublicKey: pub, tokenHash: Credentials.sha256Hex(token), wgPublicKey: wg)
    }

    func applyPairing(_ info: PairingInfo, mode: ConnectionMode) {
        tunnel.stop()
        self.mode = mode
        lanHost = info.lan
        miniHostKey = info.hostkey
        if let wg = info.wg {
            wgServerPub = wg.pub
            wgPort = wg.port
        }
        limits = nil
        agentVersion = nil
    }

    enum CheckState: Equatable { case waiting, running, ok, failed(String) }

    /// Tour step: can we reach the host Mac, log in as the jump user, and talk to the agent?
    func runChecks(update: @escaping (Int, CheckState) -> Void) async {
        for i in 0..<3 { update(i, .waiting) }
        tunnel.stop()

        update(0, .running)
        guard let jump = await resolveJump() else { update(0, .failed("Custom mode: check your host in Settings.")); return }
        if await Reach.canConnect(host: jump.hostName, port: 22, timeout: 4) {
            update(0, .ok)
        } else {
            let fix: String
            switch mode {
            case .home: fix = "Are you on the same Wi-Fi as the host Mac, with Remote Login on?"
            case .wireguard: fix = "Away from home? Turn on the Homestack tunnel in the WireGuard app, and check the router port forward."
            case .tailscale: fix = "Is Tailscale running on both Macs, and is the name right?"
            case .custom: fix = "Check your host in Settings."
            }
            update(0, .failed(fix))
            return
        }

        update(1, .running)
        ensureConnected()
        var waited = 0
        while !tunnel.isActive && waited < 20 { try? await Task.sleep(nanoseconds: 100_000_000); waited += 1 }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if case .failed(let msg) = tunnel.state {
            update(1, .failed(hint(for: msg)))
            return
        }
        update(1, .ok)

        update(2, .running)
        for _ in 0..<10 {
            if let client, let h = try? await client.health() {
                agentVersion = h.version
                tunnel.markUp()
                limits = try? await client.limits()
                if limits == nil {
                    update(2, .failed("The agent didn't accept the token. Run the tour again from the start."))
                    return
                }
                paired = true
                update(2, .ok)
                await refresh()
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        update(2, .failed("The agent isn't answering. On the host Mac run: sudo launchctl kickstart -k system/dev.homestack.agent"))
    }

    /// Tour step for same-Mac setups: installed? token readable? agent answering?
    func runLocalChecks(update: @escaping (Int, CheckState) -> Void) async {
        for i in 0..<3 { update(i, .waiting) }
        update(0, .running)
        recheckHost()
        guard isHost else {
            update(0, .failed("Not installed yet. Run the command from the previous step and wait for Done."))
            return
        }
        update(0, .ok)
        update(1, .running)
        guard Keychain.readHostToken() != nil else {
            update(1, .failed("Can't read the Homestack key from your Keychain. If macOS asked, click Always Allow. "
                              + "Or run: ./host/install.sh --repair"))
            return
        }
        update(1, .ok)
        update(2, .running)
        for _ in 0..<15 {
            if let client, let h = try? await client.health() {
                agentVersion = h.version
                hostReachable = true
                limits = try? await client.limits()
                if limits == nil {
                    update(2, .failed("The agent didn't accept this Mac's key. Run: ./host/install.sh --repair"))
                    return
                }
                paired = true
                update(2, .ok)
                await refresh()
                return
            }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        update(2, .failed("The agent isn't answering. Run: sudo launchctl kickstart -k system/dev.homestack.agent"))
    }

    // MARK: host-only actions (menu on the host Mac)

    func stopAll() async {
        for vm in vms where vm.isRunning { await stop(vm) }
    }

    /// Restarts the agent service. macOS asks for an admin password.
    func restartAgent() {
        let script = "do shell script \"launchctl kickstart -k system/dev.homestack.agent\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if let err { lastError = "Couldn't restart the agent: \(err[NSAppleScript.errorMessage] ?? "cancelled")" }
        hostReachable = false
        startPolling()
    }

    /// Opens Terminal with ./host/install.sh --check (or --repair / --update).
    func runHostScript(_ flag: String) {
        guard ["--check", "--repair", "--update"].contains(flag) else { return }
        guard let repo = UserDefaults.standard.string(forKey: "repoPath"),
              FileManager.default.fileExists(atPath: repo + "/host/install.sh") else {
            lastError = "Can't find the Homestack folder. In Terminal: cd to it and run ./host/install.sh \(flag)"
            return
        }
        let script = AppFiles.file("host\(flag).command")
        let text = "#!/bin/sh\ncd '\(repo)' && ./host/install.sh \(flag)\n"
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch { lastError = error.localizedDescription }
    }

    // MARK: clean removal

    /// Deletes everything Homestack put on this Mac, then quits. (The host Mac side is
    /// removed with host/uninstall-host.sh.)
    func removeFromThisMac() {
        let alert = NSAlert()
        alert.messageText = "Remove Homestack from this Mac?"
        alert.informativeText = "This deletes Homestack's folder (keys and settings), its 2 Keychain items, "
            + "the optional line in ~/.ssh/config, and its settings, then quits. Your VMs on the host Mac are not "
            + "touched. Afterwards, drag Homestack.app to the Trash, and remove the Homestack tunnel in WireGuard "
            + "if you added one."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        ChildProcesses.shared.terminateAll()
        try? SMAppService.mainApp.unregister()
        SSHConfig.removeInclude()
        Keychain.delete(Keychain.tokenAccount)
        Keychain.delete(Keychain.wireGuardAccount)
        try? FileManager.default.removeItem(at: AppFiles.dir)
        // Files from Homestack 0.1-0.2, if any.
        let ssh = SSHConfig.sshDir
        for f in ["homestack_config", "homestack_known_hosts", "homestack_ed25519", "homestack_ed25519.pub",
                  "config.homestack-backup"] {
            try? FileManager.default.removeItem(at: ssh.appendingPathComponent(f))
        }
        if let id = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: id)
        }
        NSApp.terminate(nil)
    }

    // MARK: launch at login (needs the bundled .app)

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                objectWillChange.send()
            } catch {
                lastError = "Launch at login needs the bundled app (scripts/bundle.sh): \(error.localizedDescription)"
            }
        }
    }
}
