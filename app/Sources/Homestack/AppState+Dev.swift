import AppKit
import Foundation
import UniformTypeIdentifiers

/// Developer features: snapshots, clones, .hsvm export/import, and port forwarding.
extension AppState {
    // MARK: snapshots

    func loadSnapshots(_ vm: String) async -> [Snapshot] {
        guard let client else { return [] }
        do { return try await client.snapshots(vm) } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    func takeSnapshot(_ vm: VM, label: String = "") async {
        await run(vm.name) { try await $0.snapshot(vm.name, label: label) }
    }

    func restoreSnapshot(_ vm: String, _ snap: Snapshot) async {
        let alert = NSAlert()
        alert.messageText = "Roll \(vm) back to “\(snap.label)”?"
        alert.informativeText = "The VM restarts. Its current state is saved as a snapshot first, so you can undo this."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        await run(vm) { try await $0.restore(vm, snapshot: snap.id) }
    }

    func deleteSnapshot(_ vm: String, _ snap: Snapshot) async {
        guard let client else { return }
        do { try await client.deleteSnapshot(vm, id: snap.id) } catch { lastError = error.localizedDescription }
    }

    // MARK: clone

    func clone(_ vm: VM) async {
        guard let name = askName(title: "Clone \(vm.name)",
                                 message: "Makes an independent copy. On APFS it takes almost no extra space at first.",
                                 suggestion: "\(vm.name)-copy") else { return }
        await run(name) { try await $0.clone(vm.name, to: name) }
    }

    // MARK: export / import

    func export(_ vm: VM) async {
        guard let client else { return }
        do {
            var job = try await client.export(vm.name)
            pending[vm.name] = job
            startPolling()
            while !job.isFinished {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                job = try await client.job(job.id)
            }
            pending[vm.name] = nil
            guard job.state == "done", let file = job.result?.file else {
                lastError = "Export failed: \(job.error ?? "unknown error")"
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file
            panel.allowedContentTypes = [UTType(filenameExtension: "hsvm") ?? .data]
            panel.message = "This file holds everything on \(vm.name)'s disk. Only share it with people you trust."
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let dest = panel.url else { return }
            busy = "Downloading \(file)…"
            defer { busy = nil }
            try await client.download(export: file, to: dest)
            NSWorkspace.shared.activateFileViewerSelecting([dest])
        } catch {
            pending[vm.name] = nil
            lastError = error.localizedDescription
        }
    }

    func importVM() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "hsvm") ?? .data]
        panel.allowsMultipleSelection = false
        panel.message = "Pick a Homestack VM file (.hsvm)"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let file = panel.url else { return }
        // "web1-20261207-101500.hsvm" -> suggest "web1"
        let stem = file.deletingPathExtension().lastPathComponent
        let suggestion = stem.split(separator: "-").dropLast(2).joined(separator: "-")
        guard let name = askName(title: "Import \(file.lastPathComponent)",
                                 message: "Name for the new VM. It gets your SSH key, and runs inside this Mac's limits.",
                                 suggestion: VMName.isValid(suggestion) ? suggestion : "imported") else { return }
        Task {
            guard let client else { return }
            busy = "Uploading \(file.lastPathComponent)…"
            defer { busy = nil }
            do {
                let job = try await client.importVM(file: file, name: name)
                pending[name] = job
                startPolling()
            } catch { lastError = error.localizedDescription }
        }
    }

    /// Make a server VM from a standard disk image: a cloud image (.qcow2/.img/.raw) or a disk from
    /// VirtualBox, VMware or Hyper-V (.vdi/.vmdk/.vhdx/.vhd/.ova). The host Mac checks and converts it.
    func importImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["qcow2", "img", "raw", "vmdk", "vdi", "vhdx", "vhd", "ova"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.message = "Pick a disk image. ARM64 cloud images work best (Ubuntu, Debian and Fedora publish them)."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let stem = file.deletingPathExtension().lastPathComponent.lowercased()
            .replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let suggestion = String(stem.prefix(24)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard let name = askName(title: "Import \(file.lastPathComponent)",
                                 message: "Name for the new server VM. Homestack checks the disk, converts it, and adds "
                                     + "your login. It needs to be an ARM64 image with cloud-init (cloud images are).",
                                 suggestion: VMName.isValid(suggestion) ? suggestion : "imported") else { return }
        let cpus = min(2, limits?.maxCpus ?? 2)
        let mem = min(2.0, limits?.maxMemoryGib ?? 2.0)
        Task {
            guard let client else { return }
            busy = "Uploading \(file.lastPathComponent)…"
            defer { busy = nil }
            do {
                let job = try await client.importImage(file: file, name: name, cpus: cpus, memoryGib: mem, diskGib: 20)
                pending[name] = job
                startPolling()
            } catch { lastError = error.localizedDescription }
        }
    }

    // MARK: ports

    func loadPorts(_ vm: String) async -> [PortInfo] {
        guard let client else { return [] }
        do { return try await client.ports(vm) } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    func isForwarding(_ vm: String, _ port: Int) -> Bool { forwards["\(vm):\(port)"]?.isRunning == true }

    /// Makes a port inside the VM reachable at localhost on this Mac (and opens it in the browser).
    func forward(_ vm: VM, port: Int, openBrowser: Bool = true) async {
        let key = "\(vm.name):\(port)"
        await updateSSHConfig()
        var local = port
        let taken = await Reach.canConnect(host: "127.0.0.1", port: UInt16(port), timeout: 0.2)
        if forwards[key]?.isRunning != true && (port < 1024 || taken) {
            local = 20000 + (port % 10000)  // the same port is taken on this Mac (or needs root)
        } else if forwards[key]?.isRunning == true, let p = forwardPorts[key] {
            local = p
        }
        if forwards[key]?.isRunning != true {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            var args: [String] = []
            if isHost || mode != .custom { args += ["-F", SSHConfig.managedFile.path] }
            args += ["-N", "-T", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes",
                     "-o", "ServerAliveInterval=20",
                     "-L", "127.0.0.1:\(local):127.0.0.1:\(port)", "--", vm.hostAlias]
            p.arguments = args
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { lastError = error.localizedDescription; return }
            ChildProcesses.shared.add(p)
            forwards[key] = p
            forwardPorts[key] = local
        }
        for _ in 0..<20 {
            if await Reach.canConnect(host: "127.0.0.1", port: UInt16(local), timeout: 0.3) {
                if openBrowser, let url = URL(string: "http://localhost:\(local)") { NSWorkspace.shared.open(url) }
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        lastError = "Couldn't forward port \(port) from \(vm.name)."
    }

    func stopForward(_ vm: String, _ port: Int) {
        forwards["\(vm):\(port)"]?.terminate()
        forwards["\(vm):\(port)"] = nil
        objectWillChange.send()
    }

    // MARK: helpers

    /// Opens the VM's folder in Finder with its disk selected. The folder lives in the hidden
    /// vmhost user and is read-only for you, so nothing here can be changed by accident.
    func showInFinder(_ vm: VM) {
        guard let path = vm.folder else { return }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let fm = FileManager.default
        guard fm.isReadableFile(atPath: dir.path) else {
            lastError = "Can't open \(vm.name)'s folder yet. Update Homestack on this Mac (./update.sh) to turn on Show in Finder."
            return
        }
        let disk = ["disk", "diffdisk"].map { dir.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
        if let disk {
            NSWorkspace.shared.activateFileViewerSelecting([disk])
        } else {
            NSWorkspace.shared.open(dir)
        }
    }

    func changeHostname(_ vm: VM) {
        let alert = NSAlert()
        alert.messageText = "Hostname for \(vm.name)"
        alert.informativeText = "The name the VM calls itself (shown in its prompt). Lowercase letters, numbers, "
            + "dashes and dots, like web1 or web1.home.arpa. It stays after restarts."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = vm.hostname ?? "lima-\(vm.name)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Change")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !host.isEmpty else { return }
        Task { await run(vm.name) { try await $0.setHostname(vm.name, host) } }
    }

    func askName(title: String, message: String, suggestion: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = suggestion
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard VMName.isValid(name) else {
            lastError = "Names use lowercase letters, numbers and dashes, and start with a letter."
            return nil
        }
        return name
    }
}
