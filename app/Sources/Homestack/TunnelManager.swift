import Foundation

/// Keeps one `ssh -N -L` tunnel open to the host Mac's jump user.
/// The agent never listens on the network; this tunnel is the only way in.
@MainActor
final class TunnelManager: ObservableObject {
    enum State: Equatable {
        case stopped
        case connecting
        case up
        case failed(String)
    }

    @Published private(set) var state: State = .stopped

    private var process: Process?
    private var wantRunning = false
    private var retryTask: Task<Void, Never>?
    private var stderrBuffer = ""

    /// Host aliases and user@host strings only. Blocks anything that could be read as an ssh option.
    nonisolated static func isSafeHost(_ s: String) -> Bool {
        !s.isEmpty && !s.hasPrefix("-")
            && s.range(of: #"^[A-Za-z0-9._@:\-]+$"#, options: .regularExpression) != nil
    }

    /// destination: "homestack-jump" (with Homestack's own config file) or your custom host alias.
    func start(destination: String, configFile: URL?, localPort: Int, remotePort: Int) {
        guard Self.isSafeHost(destination) else {
            state = .failed("Host name has invalid characters.")
            return
        }
        wantRunning = true
        starting = true
        state = .connecting
        Task { @MainActor in
            // An older Homestack (or a crash) may have left its tunnel behind, still
            // holding the local port. Clear it first, then connect.
            await Self.reclaimPort(localPort, remotePort: remotePort)
            starting = false
            guard wantRunning else { state = .stopped; return }
            launch(destination: destination, configFile: configFile, localPort: localPort, remotePort: remotePort)
        }
    }

    private var starting = false
    var isActive: Bool { process != nil || starting }

    /// Ends leftover Homestack tunnels for this exact forward (never anything else), and
    /// waits until the port is free.
    nonisolated static func reclaimPort(_ localPort: Int, remotePort: Int) async {
        let pattern = "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)"
        guard await Reach.canConnect(host: "127.0.0.1", port: UInt16(localPort), timeout: 0.3) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-u", "\(getuid())", "-f", pattern]
        try? p.run()
        p.waitUntilExit()
        for _ in 0..<20 {
            if !(await Reach.canConnect(host: "127.0.0.1", port: UInt16(localPort), timeout: 0.2)) { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func stop() {
        wantRunning = false
        retryTask?.cancel()
        starting = false
        let old = process
        process = nil
        old?.terminate()
        state = .stopped
    }

    private func launch(destination: String, configFile: URL?, localPort: Int, remotePort: Int) {
        let old = process
        process = nil
        old?.terminate()
        stderrBuffer = ""
        state = .connecting

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var args: [String] = []
        if let configFile { args += ["-F", configFile.path] }
        args += [
            "-N", "-T",
            "-o", "BatchMode=yes",  // never prompt; keys only
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=20",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=10",
            "-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)",
            "--", destination,
        ]
        p.arguments = args
        let errPipe = Pipe()
        p.standardError = errPipe
        p.standardOutput = FileHandle.nullDevice
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in self?.stderrBuffer += text }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in
                guard let self else { return }
                errPipe.fileHandleForReading.readabilityHandler = nil
                // Ignore exits of an older ssh we already replaced or stopped on purpose.
                guard self.process === proc else { return }
                let msg = self.stderrBuffer
                    .split(separator: "\n").last.map(String.init) ?? "ssh exited (\(proc.terminationStatus))"
                self.process = nil
                guard self.wantRunning else { self.state = .stopped; return }
                self.state = .failed(msg)
                // Reconnect after a short pause (Wi-Fi changes, host Mac reboot...).
                self.retryTask?.cancel()
                self.retryTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if self.wantRunning && self.process == nil {
                        self.launch(destination: destination, configFile: configFile,
                                    localPort: localPort, remotePort: remotePort)
                    }
                }
            }
        }
        do {
            try p.run()
            ChildProcesses.shared.add(p)
            process = p
        } catch {
            state = .failed("Could not start ssh: \(error.localizedDescription)")
        }
    }

    /// Called by AppState once the agent answers /health through the tunnel.
    func markUp() {
        if process != nil { state = .up }
    }
}

/// Every ssh we start, so we can end them all when Homestack quits (no orphans).
final class ChildProcesses: @unchecked Sendable {
    static let shared = ChildProcesses()
    private var procs: [Process] = []
    private let lock = NSLock()

    func add(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        procs.removeAll { !$0.isRunning }
        procs.append(p)
    }

    func terminateAll() {
        lock.lock(); defer { lock.unlock() }
        procs.filter(\.isRunning).forEach { $0.terminate() }
        procs.removeAll()
    }
}
