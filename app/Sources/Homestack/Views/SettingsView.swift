import AppKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    @LocalState private var tokenField = ""
    @LocalState private var includeInstalled = SSHConfig.includeInstalled
    @LocalState private var message: String?

    var body: some View {
        Form {
            Section {
                Picker("Connect", selection: Binding(get: { state.mode }, set: { state.mode = $0; state.disconnect() })) {
                    ForEach(ConnectionMode.allCases.filter(\.isAvailable)) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                Text(state.mode.detail).font(.caption).foregroundStyle(.secondary)

                switch state.mode {
                case .home:
                    TextField("Host Mac name", text: $state.lanHost, prompt: Text("My-Mac.local"))
                case .wireguard:
                    TextField("Host Mac name at home", text: $state.lanHost, prompt: Text("My-Mac.local"))
                    TextField("Home address", text: $state.wgEndpoint, prompt: Text("Your home IP or router name"))
                    if !state.wgEndpoint.isEmpty && !WireGuardKeys.isValidEndpoint(state.wgEndpoint) {
                        Text("Use an IP address or a name like myhome.example.net (no port).")
                            .font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        Text("If your home address changes, update it here and save a new tunnel file.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Save tunnel file") {
                            do {
                                try WireGuardKeys.export(serverPub: state.wgServerPub, endpoint: state.wgEndpoint,
                                                         port: state.wgPort)
                                message = "Shown in Finder. Import it in WireGuard, then it's safe to delete."
                            } catch { message = error.localizedDescription }
                        }
                        .disabled(!WireGuardKeys.isValidEndpoint(state.wgEndpoint) || state.wgServerPub.isEmpty)
                    }
                case .tailscale:
                    TextField("Host Mac name at home", text: $state.lanHost, prompt: Text("My-Mac.local"))
                    HStack {
                        TextField("Host Mac's Tailscale name", text: $state.tailscaleHost, prompt: Text("my-mac"))
                        Button("Find") {
                            if let found = TailscaleCLI.findHost(near: state.lanHost) {
                                state.tailscaleHost = found
                                message = "Found \(found) on your Tailscale network."
                            } else {
                                message = "Couldn't find it. Is Tailscale running and signed in on both Macs?"
                            }
                        }
                    }
                    Text("Install Tailscale on both Macs and sign in to the same account. Keep \"Tailscale SSH\" off.")
                        .font(.caption).foregroundStyle(.secondary)
                case .custom:
                    TextField("Host from your ~/.ssh/config", text: $state.customHost, prompt: Text("homestack-jump"))
                }
            } header: { Text("Host Mac") }

            Section {
                Picker("Open VMs in", selection: Binding(get: { state.connectApp }, set: { state.connectApp = $0 })) {
                    ForEach(ConnectApp.allCases) { Text($0.label).tag($0) }
                }
                HStack {
                    Text(includeInstalled
                         ? "ssh hs-<name> works everywhere, and VS Code can open VMs."
                         : "Optional: one line in ~/.ssh/config so ssh hs-<name> and VS Code work everywhere.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if includeInstalled {
                        Button("Remove the line") {
                            SSHConfig.removeInclude()
                            includeInstalled = SSHConfig.includeInstalled
                            message = "Removed. Your ~/.ssh/config is back to how it was."
                        }
                    } else {
                        Button("Add the line") {
                            do {
                                try SSHConfig.installInclude()
                                includeInstalled = true
                                message = "Added one line. A backup of your old config is in Homestack's folder."
                            } catch {
                                message = "Couldn't edit ~/.ssh/config: \(error.localizedDescription)"
                            }
                        }
                    }
                }
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { state.autoCheckUpdates },
                    set: { state.autoCheckUpdates = $0; state.startUpdateChecks() }))
                    .disabled(!UpdateChecker.isAvailable)
                Text(UpdateChecker.isAvailable
                     ? "Asks GitHub every few hours. When there's something new, Homestack asks before updating."
                     : "Run ./update.sh once to turn this on.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Open Homestack at login", isOn: Binding(
                    get: { state.launchAtLogin }, set: { state.launchAtLogin = $0 }))
            } header: { Text("General") }

            Section {
                Text("Let Claude Code, Claude Desktop, Cursor and other AI tools create VMs, run commands, "
                     + "deploy with a checkpoint and roll back, through the Homestack MCP server. "
                     + "They ask you before anything destructive.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                copyRow("Claude Code", "claude mcp add homestack -- python3 \"\(mcpPath)\"")
                copyRow("Claude Desktop / Cursor (JSON)",
                        "\"homestack\": { \"command\": \"python3\", \"args\": [\"\(mcpPath)\"] }")
                Text("The first time, macOS may ask to let it read Homestack's key from your Keychain: "
                     + "click Always Allow.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("AI tools (MCP)") }

            Section {
                DisclosureGroup("Advanced") {
                    SecureField("Paste a token from homestack-agent init", text: $tokenField)
                    HStack {
                        Text(state.hasToken ? "A token is saved in your Keychain." : "No token saved yet.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Save token") {
                            state.saveToken(tokenField)
                            tokenField = ""
                            message = "Token saved to Keychain."
                        }
                        .disabled(tokenField.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    TextField("Agent port on the host Mac", value: $state.remotePort, format: .number.grouping(.never))
                    TextField("Local tunnel port", value: $state.localPort, format: .number.grouping(.never))
                }
            }

            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }

            Section {
                HStack {
                    Text("Homestack keeps everything in one folder, two Keychain items and one settings file.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show folder") { NSWorkspace.shared.open(AppFiles.dir) }
                }
                Button("Remove Homestack from this Mac…", role: .destructive) { state.removeFromThisMac() }
            } header: { Text("Your Mac") }

            HStack {
                Button("Run the guided tour again") {
                    openWindow(id: "tour")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Reconnect") { state.disconnect(); state.ensureConnected() }
                    .disabled(!state.isConfigured)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.bottom, 8)
    }

    /// Where the Homestack folder is (install.sh records it; ~/Developer/Homestack otherwise).
    private var mcpPath: String {
        let repo = UserDefaults.standard.string(forKey: "repoPath")
            ?? (NSHomeDirectory() + "/Developer/Homestack")
        return repo + "/mcp/homestack_mcp.py"
    }

    private func copyRow(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.medium))
            HStack(alignment: .top) {
                Text(text).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    message = "Copied."
                }
            }
        }
    }
}
