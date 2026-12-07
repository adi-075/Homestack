import AppKit
import SwiftUI

/// Step-by-step pairing of this client Mac with the host Mac.
/// Every secret is made here; the host Mac only ever gets public keys and a token hash.
struct TourView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    enum Step: Int, CaseIterable { case welcome, placement, local, mode, mini, pair, remote, test, done }
    enum Placement { case thisMac, otherMac }

    @LocalState private var step: Step = .welcome
    @LocalState private var placement: Placement = .thisMac
    @LocalState private var mode: ConnectionMode = .home
    @LocalState private var prepared: AppState.Prepared?
    @LocalState private var prepError: String?
    @LocalState private var pairCode = ""
    @LocalState private var pairInfo: PairingInfo?
    @LocalState private var pairError: String?
    @LocalState private var tailscaleName = ""
    @LocalState private var endpoint = ""
    @LocalState private var addInclude = false
    @LocalState private var copied: String?
    @LocalState private var checks: [AppState.CheckState] = [.waiting, .waiting, .waiting]
    @LocalState private var testing = false
    @LocalState private var exportMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            progress
                .padding([.horizontal, .top], 20)
            ScrollView {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            Divider()
            footer
                .padding(14)
        }
        .frame(width: 560, height: 520)
    }

    // MARK: chrome

    private var visibleSteps: [Step] {
        switch placement {
        case .thisMac: return [.welcome, .placement, .local, .test, .done]
        case .otherMac: return Step.allCases.filter { $0 != .local && ($0 != .remote || mode != .home) }
        }
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(visibleSteps, id: \.self) { s in
                Capsule()
                    .fill(s.rawValue <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                    .frame(height: 4)
            }
        }
    }

    private var footer: some View {
        HStack {
            if step != .welcome && step != .done {
                Button("Back") { go(-1) }
            }
            Spacer()
            switch step {
            case .welcome: Button("Get started") { go(1) }.keyboardShortcut(.defaultAction)
            case .placement:
                Button("Continue") {
                    if placement == .thisMac { prepare() } else { go(1) }
                }.keyboardShortcut(.defaultAction)
            case .local: Button("It finished") { go(1) }.keyboardShortcut(.defaultAction)
            case .mode: Button("Continue") { prepare() }.keyboardShortcut(.defaultAction)
            case .mini: Button("I ran it") { go(1) }.keyboardShortcut(.defaultAction)
            case .pair:
                Button("Continue") { applyPair() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pairInfo == nil || (mode == .tailscale && !TunnelManager.isSafeHost(tailscaleName)))
            case .remote:
                Button("Continue") { go(1) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(mode == .wireguard && !WireGuardKeys.isValidEndpoint(endpoint))
            case .test:
                Button(testButtonTitle) {
                    if allPassed { go(1) } else { runTests() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(testing)
            case .done:
                Button("Close") { dismiss() }
                Button("Create your first VM") {
                    dismiss()
                    openWindow(id: "create")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func go(_ delta: Int) {
        let steps = visibleSteps
        guard let i = steps.firstIndex(of: step) else { return }
        let next = min(max(i + delta, 0), steps.count - 1)
        step = steps[next]
        if step == .test { runTests() }
    }

    // MARK: steps

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome: welcome
        case .placement: placementPicker
        case .local: localSetup
        case .mode: modePicker
        case .mini: miniSetup
        case .pair: pairing
        case .remote: remote
        case .test: tests
        case .done: done
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "server.rack").font(.system(size: 34)).foregroundStyle(Color.accentColor)
            Text("Welcome to Homestack").font(.title2.weight(.semibold))
            Text("Spin up Linux servers and desktops in seconds, save and roll back their state, "
                 + "and let your AI tools use them. Right here, or on another Mac you own.")
            VStack(alignment: .leading, spacing: 8) {
                Label("About 5 minutes", systemImage: "clock")
                Label("Homebrew (the installer offers to set it up)", systemImage: "shippingbox")
                Label("Nothing is installed in your own account. VMs live in a separate, locked-down user.",
                      systemImage: "lock.shield")
            }
            .foregroundStyle(.secondary)
        }
    }

    private var placementPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Where should your VMs run?").font(.title3.weight(.semibold))
            choice(placement == .thisMac, "On this Mac", "laptopcomputer",
                   "Simplest. Nothing else to set up. VMs pause while this Mac sleeps.") { placement = .thisMac }
            choice(placement == .otherMac, "On another Mac", "desktopcomputer",
                   "A Mac mini, iMac or old laptop that stays on. Use its VMs from this Mac over your home network.") {
                placement = .otherMac
            }
            Text("You can add another Mac later.").font(.caption).foregroundStyle(.secondary)
            Toggle("Optional: let me type ssh hs-<name> in any terminal and use VS Code (adds one line to ~/.ssh/config)",
                   isOn: $addInclude)
                .font(.caption)
            if let prepError { Text(prepError).font(.caption).foregroundStyle(.red) }
        }
    }

    private func choice(_ selected: Bool, _ title: String, _ symbol: String, _ detail: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Label(title, systemImage: symbol).font(.body.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8)
                .stroke(selected ? Color.accentColor : Color.secondary.opacity(0.3)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var localSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up Homestack on this Mac").font(.title3.weight(.semibold))
            Text("One command. It asks for your password, installs what's missing (Lima, Python), "
                 + "and creates the locked-down user your VMs run as.")
                .foregroundStyle(.secondary)
            stepBox(1, "Run this in Terminal (no sudo)", code: localCommand)
            Button("Open it in Terminal for me") { runInTerminal(localCommand) }
            Text("When it says Done, come back and click It finished.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How will you reach your host Mac?").font(.title3.weight(.semibold))
            Text("Pick Tailscale to use your VMs away from home too (screens, shells, everything). "
                 + "You can switch later in Settings.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(ConnectionMode.tourChoices) { m in
                Button { if m.isAvailable { mode = m } } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: mode == m ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(mode == m ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Label(m.title, systemImage: m.symbol).font(.body.weight(.medium))
                                if !m.isAvailable {
                                    Text("Coming soon")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6).padding(.vertical, 1)
                                        .background(Capsule().fill(Color.secondary.opacity(0.2)))
                                }
                            }
                            Text(m.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .stroke(mode == m ? Color.accentColor : Color.secondary.opacity(0.3)))
                    .contentShape(Rectangle())
                    .opacity(m.isAvailable ? 1 : 0.5)
                }
                .buttonStyle(.plain)
                .disabled(!m.isAvailable)
            }
            Toggle("Optional: let me type ssh hs-<name> in any terminal and use VS Code (adds one line to ~/.ssh/config)",
                   isOn: $addInclude)
                .font(.caption)
            if let prepError { Text(prepError).font(.caption).foregroundStyle(.red) }
        }
    }

    private var miniSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up the host Mac").font(.title3.weight(.semibold))
            Text("Do these on the host Mac, in Terminal, signed in as your normal admin account.")
                .foregroundStyle(.secondary)
            stepBox(1, "Download Homestack", code: downloadCommand)
            stepBox(2, "Turn on Remote Login",
                    text: "System Settings → General → Sharing → Remote Login (on). The installer checks this too.")
            if mode == .tailscale {
                stepBox(3, "Install Tailscale on both Macs and sign in to the same account",
                        text: "Keep \"Tailscale SSH\" off. Homestack uses normal SSH.")
            }
            stepBox(mode == .tailscale ? 4 : 3, "Run the installer (no sudo; it asks for your password)",
                    code: setupCommand)
            Text("The installer checks the Mac, installs anything missing (Homebrew, Lima, QEMU"
                 + (mode == .wireguard ? ", WireGuard" : "") + "), sets up Homestack, double-checks everything, "
                 + "and prints a pairing code starting with hs1:")
                .font(.caption).foregroundStyle(.secondary)
            Text("This command only holds public keys and a fingerprint of your token, so it's safe to AirDrop or "
                 + "paste over Universal Clipboard. When it finishes it prints a pairing code starting with hs1:")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var pairing: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste the pairing code").font(.title3.weight(.semibold))
            Text("The setup on the host Mac printed a line starting with hs1:. Copy it here.")
                .foregroundStyle(.secondary)
            TextField("hs1:…", text: $pairCode, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...5)
                .font(.system(.caption, design: .monospaced))
                .onChange(of: pairCode) { code in
                    pairError = nil
                    pairInfo = nil
                    guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    do { pairInfo = try PairingInfo.parse(code) } catch { pairError = error.localizedDescription }
                }
            if let info = pairInfo {
                Label("Found \(info.lan)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                if mode == .wireguard && info.wg == nil {
                    Text("This code was made without WireGuard. Go back and re-run the setup command shown there.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if let pairError { Text(pairError).font(.caption).foregroundStyle(.red) }
            if mode == .tailscale {
                HStack {
                    TextField("Host Mac's Tailscale name (for example my-mac)", text: $tailscaleName)
                    Button("Find") {
                        tailscaleName = TailscaleCLI.findHost(near: pairInfo?.lan ?? state.lanHost) ?? tailscaleName
                    }
                }
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var remote: some View {
        VStack(alignment: .leading, spacing: 12) {
            if mode == .wireguard {
                Text("Reaching home from outside").font(.title3.weight(.semibold))
                stepBox(1, "On your home router, forward one port",
                        text: "UDP \(pairInfo?.wg?.port ?? 51820) → your host Mac. Give the host Mac a fixed IP "
                            + "(DHCP reservation). Never forward port 22.")
                VStack(alignment: .leading, spacing: 6) {
                    Text("2. Your home address").font(.body.weight(.medium))
                    TextField("Home IP, or a name your router gives you", text: $endpoint)
                        .textFieldStyle(.roundedBorder)
                    Text("Find it on your router's status page (\"WAN IP\"). If it starts with 100.64–100.127, your "
                         + "internet provider shares it (CGNAT) and port forwarding won't work; use Tailscale instead.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("3. Add the tunnel to WireGuard").font(.body.weight(.medium))
                    HStack {
                        if !WireGuardKeys.appInstalled {
                            Link("Get WireGuard (free)", destination: WireGuardKeys.appStoreURL)
                        }
                        Button("Save tunnel file") {
                            do {
                                try WireGuardKeys.export(serverPub: pairInfo?.wg?.pub ?? state.wgServerPub,
                                                         endpoint: endpoint, port: pairInfo?.wg?.port ?? state.wgPort)
                                state.wgEndpoint = endpoint
                                exportMessage = "Shown in Finder."
                            } catch { exportMessage = error.localizedDescription }
                        }
                        .disabled(!WireGuardKeys.isValidEndpoint(endpoint))
                        Button("Delete the file") {
                            WireGuardKeys.deleteExport()
                            exportMessage = "Deleted. (It held a private key.)"
                        }
                    }
                    Text("In WireGuard: Import tunnel(s) from file → Homestack.conf, then click Delete the file. "
                         + "Tip: edit the tunnel and turn on On-Demand for Wi-Fi except your home network.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let exportMessage { Text(exportMessage).font(.caption) }
                }
                Text("Only your host Mac goes through WireGuard. Everything else stays on your normal connection.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Tailscale").font(.title3.weight(.semibold))
                Text("Make sure Tailscale is running and signed in on both Macs. Homestack will connect to "
                     + "\(tailscaleName.isEmpty ? "your host Mac" : tailscaleName) over it.")
            }
        }
    }

    private var tests: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Checking the connection").font(.title3.weight(.semibold))
            if placement == .thisMac {
                checkRow(0, "Homestack is installed on this Mac")
                checkRow(1, "This app can unlock it (Keychain)")
                checkRow(2, "Talk to the Homestack agent")
            } else {
                checkRow(0, "Reach the host Mac")
                checkRow(1, "Log in with your key (locked-down jump user)")
                checkRow(2, "Talk to the Homestack agent")
            }
            if mode == .wireguard {
                Text("At home, Homestack talks to the host Mac directly. Away, it uses WireGuard automatically.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 34)).foregroundStyle(.green)
            Text("You're all set").font(.title2.weight(.semibold))
            Text("Homestack lives in your menu bar. It only connects while you use it, and VMs nobody is using "
                 + "stop on their own to free memory.")
            VStack(alignment: .leading, spacing: 6) {
                Label("Server VMs open in Terminal or VS Code", systemImage: "terminal")
                Label("Desktop VMs open in Screen Sharing", systemImage: "display")
                Label("Snapshots and clones from each VM's menu", systemImage: "camera.on.rectangle")
                Label("AI tools: Settings → AI tools (MCP)", systemImage: "sparkles")
                Label("Anytime: ./host/install.sh --check", systemImage: "stethoscope")
            }
            .foregroundStyle(.secondary)
        }
    }

    // MARK: pieces

    private func stepBox(_ n: Int, _ title: String, code: String? = nil, text: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(n). \(title)").font(.body.weight(.medium))
            if let text { Text(text).font(.callout).foregroundStyle(.secondary) }
            if let code {
                HStack(alignment: .top) {
                    Text(code)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(copied == code ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        copied = code
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
            }
        }
    }

    private func checkRow(_ i: Int, _ title: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                switch checks[i] {
                case .waiting: Image(systemName: "circle").foregroundStyle(.secondary)
                case .running: ProgressView().controlSize(.small)
                case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if case .failed(let why) = checks[i] {
                    Text(why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var downloadCommand: String {
        "git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack && cd ~/Developer/Homestack"
    }

    private var localCommand: String {
        guard let p = prepared else { return "(go back one step)" }
        return "[ -d ~/Developer/Homestack ] || git clone https://github.com/adi-075/Homestack.git ~/Developer/Homestack\n"
            + "cd ~/Developer/Homestack && ./host/install.sh --local --key '\(p.sshPublicKey)'"
    }

    /// Writes the command to a .command file (holds only a public key) and opens it in Terminal.
    private func runInTerminal(_ command: String) {
        let url = AppFiles.file("setup.command")
        let script = "#!/bin/zsh\n" + command + "\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch {
            prepError = error.localizedDescription
        }
    }

    private var setupCommand: String {
        guard let p = prepared else { return "(go back one step)" }
        var cmd = "./host/install.sh --mode \(mode.rawValue) \\\n  --key '\(p.sshPublicKey)' \\\n  --token-hash \(p.tokenHash)"
        if let wg = p.wgPublicKey { cmd += " \\\n  --wg-peer '\(wg)'" }
        return cmd
    }

    private var allPassed: Bool { checks.allSatisfy { $0 == .ok } }

    private var testButtonTitle: String {
        if testing { return "Checking…" }
        return allPassed ? "Continue" : "Check again"
    }

    // MARK: actions

    private func prepare() {
        prepError = nil
        do {
            prepared = try state.prepareCredentials(for: mode)
            if addInclude { try? SSHConfig.installInclude() }
            go(1)
        } catch {
            prepError = error.localizedDescription
        }
    }

    private func applyPair() {
        guard let info = pairInfo else { return }
        if mode == .wireguard && info.wg == nil { return }
        state.applyPairing(info, mode: mode)
        if mode == .tailscale { state.tailscaleHost = tailscaleName }
        if mode == .wireguard && endpoint.isEmpty { endpoint = state.wgEndpoint }
        go(1)
    }

    private func runTests() {
        if mode == .wireguard && WireGuardKeys.isValidEndpoint(endpoint) { state.wgEndpoint = endpoint }
        testing = true
        Task {
            if placement == .thisMac {
                await state.runLocalChecks { i, s in checks[i] = s }
            } else {
                await state.runChecks { i, s in checks[i] = s }
            }
            testing = false
        }
    }
}
