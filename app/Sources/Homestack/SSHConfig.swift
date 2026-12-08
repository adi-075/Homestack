import AppKit
import Foundation

/// Everything Homestack keeps on this Mac lives in ONE folder:
/// ~/Library/Application Support/Homestack (plus 2 Keychain items and the usual settings file).
enum AppFiles {
    static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let d = base.appendingPathComponent("Homestack", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return d
    }
    static func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
}

/// Writes Homestack's own ssh_config (inside AppFiles.dir). Your ~/.ssh is left alone unless
/// you opt in to the one-line Include so `ssh hs-<name>` works in any terminal.
enum SSHConfig {
    static var sshDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh") }
    static var managedFile: URL { AppFiles.file("ssh_config") }
    static var knownHosts: URL { AppFiles.file("known_hosts") }
    static var userConfig: URL { sshDir.appendingPathComponent("config") }
    static var includeLine: String { "Include \"\(managedFile.path)\"" }

    static let jumpAlias = "homestack-jump"
    static let miniKeyAlias = "homestack-mini"

    struct Jump {
        let hostName: String   // LAN name, 10.66.0.1 (WireGuard) or Tailscale name
        let hostKey: String?   // pinned host Mac key from the pairing code
    }

    /// jump: Homestack-managed route to the host Mac. customHost: your own alias (custom mode).
    static func write(vms: [VM], jump: Jump?, customHost: String?, local: Bool = false) {
        let keyLines: [String] = FileManager.default.fileExists(atPath: Credentials.sshKey.path)
            ? ["  IdentityFile \"\(Credentials.sshKey.path)\"", "  IdentitiesOnly yes"] : []
        let known = "  UserKnownHostsFile \"\(knownHosts.path)\""
        var text = "# Managed by Homestack. Changes here are overwritten.\n\n"
        var via = ""
        if local {
            // VMs run on this Mac: their SSH ports are on 127.0.0.1, no hop needed.
        } else if let jump, TunnelManager.isSafeHost(jump.hostName) {
            via = jumpAlias
            var block: [String] = [
                "Host \(jumpAlias)",
                "  HostName \(jump.hostName)",
                "  User hsjump",
            ]
            block += keyLines
            block += [
                "  HostKeyAlias \(miniKeyAlias)",
                known,
                "  StrictHostKeyChecking \(jump.hostKey == nil ? "accept-new" : "yes")",
                "  ForwardAgent no",
                "  ConnectTimeout 10",
                "  ServerAliveInterval 20",
            ]
            text += block.joined(separator: "\n") + "\n\n"
            if let key = jump.hostKey { pinMiniKey(key) }
        } else if let customHost, TunnelManager.isSafeHost(customHost) {
            via = customHost
        } else {
            return
        }
        // Our files live in "Application Support" (with a space). ProxyJump would pass that
        // path to the second ssh unquoted and break, so hop with a quoted ProxyCommand.
        let hop: String? = local ? nil : via == jumpAlias
            ? "  ProxyCommand /usr/bin/ssh -F \"\(managedFile.path)\" -W %h:%p \(jumpAlias)"
            : "  ProxyJump \(via)"
        for vm in vms.sorted(by: { $0.name < $1.name }) where VMName.isValid(vm.name) && vm.sshPort > 0 {
            var block: [String] = [
                "Host \(vm.hostAlias)",
                "  HostName 127.0.0.1",
                "  Port \(vm.sshPort)",
                "  User \(vm.sshUser)",
            ]
            if let hop { block.append(hop) }
            block += keyLines
            block += [
                "  HostKeyAlias \(vm.hostAlias)",
                known,
                "  StrictHostKeyChecking accept-new",
                "  ForwardAgent no",
                "  ServerAliveInterval 30",
            ]
            text += block.joined(separator: "\n") + "\n\n"
        }
        let old = try? String(contentsOf: managedFile)
        guard old != text else { return }
        try? text.write(to: managedFile, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: managedFile.path)
    }

    /// Pins the host Mac's SSH host key, so nobody can pretend to be it (no "trust on first use").
    static func pinMiniKey(_ key: String) {
        let line = "\(miniKeyAlias) \(key)"
        let existing = (try? String(contentsOf: knownHosts)) ?? ""
        let others = existing.split(separator: "\n").filter { !$0.hasPrefix(miniKeyAlias + " ") }
        let text = ([line] + others.map(String.init)).joined(separator: "\n") + "\n"
        guard text != existing else { return }
        try? text.write(to: knownHosts, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: knownHosts.path)
    }

    /// A deleted VM's host key must go, or a new VM with the same name would look like an attack.
    static func forgetHostKey(alias: String) {
        guard VMName.isValid(String(alias.dropFirst(3))) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-R", alias, "-f", knownHosts.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    static var includeInstalled: Bool {
        guard let text = try? String(contentsOf: userConfig) else { return false }
        return text.contains(includeLine)
    }

    /// Adds the Include line at the top of ~/.ssh/config (Include must come before Host blocks).
    static func installInclude() throws {
        let existing = (try? String(contentsOf: userConfig)) ?? ""
        guard !existing.contains(includeLine) else { return }
        try FileManager.default.createDirectory(at: sshDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        if !existing.isEmpty {
            let backup = AppFiles.file("ssh_config_backup")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.copyItem(at: userConfig, to: backup)
        }
        try (includeLine + "\n\n" + existing).write(to: userConfig, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: userConfig.path)
    }

    /// Takes our one line back out of ~/.ssh/config.
    static func removeInclude() {
        guard let text = try? String(contentsOf: userConfig), text.contains("Homestack") || text.contains("homestack") else { return }
        let kept = text.components(separatedBy: "\n").filter {
            !($0.hasPrefix("Include ") && $0.contains("omestack"))
        }
        var out = kept.joined(separator: "\n")
        while out.hasPrefix("\n") { out.removeFirst() }
        try? out.write(to: userConfig, atomically: true, encoding: .utf8)
    }
}

enum ConnectApp: String, CaseIterable, Identifiable {
    case terminal, vscode
    var id: String { rawValue }
    var label: String { self == .terminal ? "Terminal" : "VS Code" }
}

enum Connect {
    /// useOwnConfig: false only in custom mode (your own ~/.ssh/config host).
    static func open(_ vm: VM, with app: ConnectApp, useOwnConfig: Bool = true) {
        switch app {
        case .terminal:
            // A tiny script in Homestack's folder; Terminal runs .command files.
            guard VMName.isValid(vm.name) else { return }
            let script = AppFiles.file("\(vm.hostAlias).command")
            let cfg = useOwnConfig ? "-F '\(SSHConfig.managedFile.path)' " : ""
            let text = "#!/bin/sh\nclear\nexec /usr/bin/ssh \(cfg)\(vm.hostAlias)\n"
            do {
                try text.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
                NSWorkspace.shared.open(script)
            } catch {}
        case .vscode:
            if let url = URL(string: "vscode://vscode-remote/ssh-remote+\(vm.hostAlias)/home/\(vm.sshUser)?windowId=_blank") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// The command that opens a shell in the VM from this Mac's Terminal.
    static func command(_ vm: VM) -> String {
        SSHConfig.includeInstalled ? "ssh \(vm.hostAlias)" : "ssh -F '\(SSHConfig.managedFile.path)' \(vm.hostAlias)"
    }

    static func copyCommand(_ vm: VM) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command(vm), forType: .string)
    }
}
