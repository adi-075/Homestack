import AppKit
import CryptoKit
import Foundation

/// Omarchy (Arch + Hyprland) needs real 3D graphics, which Homestack's streamed screens can't give it.
/// UTM can: it draws the VM in its own window with the Mac's GPU (VirGL). So Homestack hands off:
/// it downloads Omarchy's official ARM installer, checks it, and makes and starts the VM in UTM.
/// The VM is UTM's, not Homestack's; Homestack never touches it again.
@MainActor
final class OmarchySetup: ObservableObject {
    enum Phase: Equatable {
        case idle
        case working(String, Double?)   // what's happening, download progress
        case done(String)               // the VM's name in UTM
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    static let utmBundleID = "com.utmapp.UTM"
    static var utmInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: utmBundleID) != nil }

    /// The same rule as desktop VMs: 16 GB+ memory, 8+ cores, and newer than a plain M1.
    static var macIsBigEnough: Bool {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        return gb >= 15.5 && ProcessInfo.processInfo.processorCount >= 8 && chip != "Apple M1"
    }

    static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    var isWorking: Bool { if case .working = phase { return true } else { return false } }

    func run() async {
        guard !isWorking else { return }
        guard Self.utmInstalled else {
            phase = .failed("Install UTM first (free), then try again.")
            return
        }
        do {
            phase = .working("Finding the latest Omarchy…", nil)
            let iso = try await Self.latestISO()
            let expected = try await Self.checksum(for: iso)
            let downloads = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
            let dest = downloads.appendingPathComponent(iso.lastPathComponent)

            var have = false
            if FileManager.default.fileExists(atPath: dest.path) {
                phase = .working("Checking the Omarchy installer you already have…", nil)
                have = (try? await Self.sha256(of: dest)) == expected
            }
            if !have {
                let free = (try? downloads.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                    .volumeAvailableCapacityForImportantUsage ?? 0
                guard free > 20 * 1_073_741_824 else {
                    throw SetupError("Omarchy needs about 20 GB free on this Mac (the installer plus the VM's disk).")
                }
                let tmp = try await download(iso)
                phase = .working("Checking the download…", nil)
                guard try await Self.sha256(of: tmp) == expected else {
                    try? FileManager.default.removeItem(at: tmp)
                    throw SetupError("The download didn't match Omarchy's published checksum, so it was deleted. Try again.")
                }
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
            }

            phase = .working("Making the VM in UTM…", nil)
            let name = try await Self.makeVM(iso: dest)
            phase = .done(name)
        } catch {
            phase = .failed((error as? SetupError)?.message ?? error.localizedDescription)
        }
    }

    func reset() { if !isWorking { phase = .idle } }

    // MARK: steps

    struct SetupError: Error {
        let message: String
        init(_ m: String) { message = m }
    }

    /// The ARM installer linked from omarchy.org (the official site), e.g. omarchy-4.6.0-aarch64.iso.
    static func latestISO() async throws -> URL {
        let (data, resp) = try await URLSession.shared.data(from: URL(string: "https://omarchy.org/")!)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let html = String(data: data, encoding: .utf8),
              let r = html.range(of: #"https://iso\.omarchy\.org/omarchy-[0-9][0-9A-Za-z.\-]*-aarch64\.iso"#,
                                 options: .regularExpression),
              let url = URL(string: String(html[r])), url.host == "iso.omarchy.org" else {
            throw SetupError("Couldn't find Omarchy's ARM installer on omarchy.org. Try again later.")
        }
        return url
    }

    /// Omarchy publishes a .sha256 next to every ISO. No checksum, no install.
    static func checksum(for iso: URL) async throws -> String {
        let url = URL(string: iso.absoluteString + ".sha256")!
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = String(data: data, encoding: .utf8),
              let r = text.range(of: #"\b[0-9a-fA-F]{64}\b"#, options: .regularExpression) else {
            throw SetupError("Couldn't get Omarchy's checksum, so nothing was downloaded. Try again later.")
        }
        return text[r].lowercased()
    }

    private func download(_ url: URL) async throws -> URL {
        let name = url.lastPathComponent
        let tmpDir = FileManager.default.temporaryDirectory
        return try await withCheckedThrowingContinuation { cont in
            let task = URLSession.shared.downloadTask(with: url) { file, resp, err in
                if let err { cont.resume(throwing: err); return }
                guard let file, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    cont.resume(throwing: SetupError("The Omarchy download failed. Try again."))
                    return
                }
                // The system deletes `file` when this returns: move it first.
                let keep = tmpDir.appendingPathComponent(UUID().uuidString + "-" + name)
                do {
                    try FileManager.default.moveItem(at: file, to: keep)
                    cont.resume(returning: keep)
                } catch { cont.resume(throwing: error) }
            }
            task.resume()
            Task { @MainActor [weak self] in
                while task.state == .running {
                    let p = task.progress
                    if p.totalUnitCount > 0 {
                        let mb = Double(p.totalUnitCount) / 1_048_576
                        self?.phase = .working(String(format: "Downloading Omarchy (%.1f GB)…", mb / 1024), p.fractionCompleted)
                    }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        }
    }

    /// SHA-256 of a big file, read in 8 MB pieces off the main thread.
    static func sha256(of file: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let h = try FileHandle(forReadingFrom: file)
            defer { try? h.close() }
            var hasher = SHA256()
            while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    /// Makes and starts the VM with UTM's AppleScript support: QEMU (Apple Virtualization has no
    /// 3D for Linux), a GPU display, the installer as a removable drive and a 64 GB disk.
    static func makeVM(iso: URL) async throws -> String {
        let gb = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let memory = gb >= 24 ? 8192 : 6144
        let cpus = min(6, max(2, ProcessInfo.processInfo.processorCount / 2))
        let path = iso.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application id "\(utmBundleID)"
            set iso to POSIX file "\(path)"
            set taken to name of every virtual machine
            set vmName to "Omarchy"
            set n to 2
            repeat while taken contains vmName
                set vmName to "Omarchy " & n
                set n to n + 1
            end repeat
            set cfg to {name:vmName, architecture:"aarch64", memory:\(memory), cpu cores:\(cpus)}
            set cfg to cfg & {drives:{{removable:true, source:iso}, {guest size:65536}}}
            set cfg to cfg & {displays:{{hardware:"virtio-gpu-gl-pci"}}}
            set vm to make new virtual machine with properties {backend:qemu, configuration:cfg}
            start vm
            activate
            return vmName
        end tell
        """
        return try await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-"]
            let input = Pipe(), out = Pipe(), err = Pipe()
            p.standardInput = input
            p.standardOutput = out
            p.standardError = err
            try p.run()
            input.fileHandleForWriting.write(Data(script.utf8))
            try? input.fileHandleForWriting.close()
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let errText = String(decoding: errData, as: UTF8.self)
            guard p.terminationStatus == 0 else {
                if errText.contains("-1743") || errText.contains("Not authorized") {
                    throw SetupError("macOS blocked Homestack from setting up UTM. Allow it in System Settings → "
                                     + "Privacy & Security → Automation → Homestack → UTM, then try again.")
                }
                throw SetupError("UTM couldn't make the VM (\(errText.trimmingCharacters(in: .whitespacesAndNewlines))). "
                                 + "The installer is in your Downloads folder if you'd like to make it in UTM yourself.")
            }
            let name = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Omarchy" : name
        }.value
    }
}
