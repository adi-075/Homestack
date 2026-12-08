import Foundation
import SwiftUI

// All models decode with .convertFromSnakeCase (memory_gib -> memoryGib).

struct VM: Codable, Identifiable, Hashable {
    var id: String { name }
    let name: String
    let status: String
    let cpus: Int
    let memoryGib: Double
    let diskGib: Double
    let sshPort: Int
    let vmType: String
    let arch: String
    let managed: Bool
    let lastActive: Double?
    let keepAwake: Bool?
    let kind: String?
    let engine: String?
    let distro: String?
    let needsReboot: Bool?
    let lastUpdate: Double?
    let sshUser: String
    let usage: Usage?
    let network: String?    // "isolated" or "shared"
    let hostname: String?   // inside the VM (newer agents)
    let folder: String?     // the VM's folder on the host Mac, readable by you (Show in Finder)
    let snapshots: Int?

    var isRunning: Bool { status == "Running" }
    var isDesktop: Bool { kind == "desktop" }
    var engineLabel: String { engine == "qemu" ? "QEMU" : "Apple VZ" }
    var hostAlias: String { "hs-\(name)" }
    var isShared: Bool { network == "shared" }
}

struct Usage: Codable, Hashable {
    let cpuPct: Double?
    let cpuAvg: Double?
    let memUsedGib: Double?
    let sessions: Int
    let history: [Double]
}

struct VMList: Codable { let vms: [VM] }

struct HostInfo: Codable, Hashable {
    let memoryPressure: Int?
    let runningMemoryGib: Double
    let claimedDiskGib: Double
    let freeDiskGib: Double
    let vms: Int
    let running: Int
    let snapshotsGib: Double?
    let exportsGib: Double?

    var pressureText: String {
        switch memoryPressure {
        case 1: return "Normal"
        case 2: return "Warning"
        case 4: return "Critical"
        default: return "Unknown"
        }
    }
}

struct ConsoleInfo: Codable {
    let name: String
    let hostPort: Int    // on the host Mac's 127.0.0.1
    let password: String
}

struct DesktopInfo: Codable {
    let name: String
    let vncPort: Int
    let vncPassword: String
    var ready: Bool? = nil       // the screen is really up inside the VM (newer agents)
    var settingUp: Bool? = nil   // still being created or updated
    var rdp: Bool? = nil         // Remote Desktop is up too (smoother, resizes with the window)
    var rdpPort: Int? = nil
    var user: String? = nil      // the VM user to log in as
}

struct Job: Codable, Identifiable, Hashable {
    let id: String
    let action: String
    let vm: String
    let state: String
    let error: String?
    let result: JobResult?
    var step: String? = nil     // what it's doing now (newer agents)
    var created: Double? = nil  // seconds since 1970

    var isFinished: Bool { state == "done" || state == "failed" }

    /// "4 min", or nil in the first minute.
    var elapsed: String? {
        guard let c = created else { return nil }
        let min = Int(Date().timeIntervalSince1970 - c) / 60
        return min >= 1 ? "\(min) min" : nil
    }
}

struct JobList: Codable { let jobs: [Job] }

struct Limits: Codable, Hashable {
    let maxVms: Int
    let maxCpus: Int
    let maxMemoryGib: Double
    let minMemoryGib: Double
    let maxDiskGib: Int
    let minDiskGib: Int
    let totalMemoryGib: Double
    let totalDiskGib: Int?
    let hostMemoryGib: Double?  // the Mac that runs the VMs (newer agents only)
    let hostCpus: Int?
    let idleStopMinutes: Int
    let vmUser: String
    let blockLan: Bool
    let engines: [String]?
    let defaultEngine: String?
    let distros: [DistroInfo]?
    let desktopMinMemoryGib: Double?
    let desktopMinDiskGib: Int?
    let desktops: Bool?                     // false: this Mac is too small for desktop VMs
    let desktopStyles: [DesktopStyleInfo]?  // XFCE, MATE, LXQt, KDE Plasma
}

struct DesktopStyleInfo: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let minMemoryGib: Double
}

extension Limits {
    var totalDiskGibValue: Int { totalDiskGib ?? 120 }
}

struct VMSpec: Codable, Hashable {
    var cpus: Int
    var memoryGib: Double
    var diskGib: Int
    var kind: String? = nil
    var engine: String? = nil
    var distro: String? = nil
    var desktop: String? = nil
    var hostname: String? = nil
}

struct DistroInfo: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let family: String
    let desktop: Bool
    let badge: String
    let color: String
    let autoUpdates: Bool
}

/// Fallback list for drawing badges before the host Mac has answered.
enum Distros {
    static let fallback: [DistroInfo] = [
        DistroInfo(id: "ubuntu", name: "Ubuntu LTS", family: "debian", desktop: true, badge: "U", color: "#E95420", autoUpdates: true),
    ]
}

struct CreateVMRequest: Codable {
    let name: String
    let cpus: Int
    let memoryGib: Double
    let diskGib: Int
    let kind: String
    let engine: String?
    let distro: String
    var sharedNetwork: Bool = false
    var desktop: String? = nil  // desktop style, for desktop VMs
    var hostname: String? = nil // nil: Lima's default (lima-<name>)
}

/// Whatever a finished job reports back (only the fields that action uses are set).
struct JobResult: Codable, Hashable {
    let id: String?
    let label: String?
    let file: String?
    let sizeGib: Double?
    let vm: String?
    let exitCode: Int?
    let checkpoint: String?
    var freedGib: Double? = nil  // storage clean-up
}

/// Where the host Mac's disk space goes. "cleanable" frees without touching any VM.
struct StorageInfo: Codable, Hashable {
    struct VMSize: Codable, Hashable {
        let name: String
        let gib: Double
        let snapshotsGib: Double
    }
    let vms: [VMSize]
    let vmsGib: Double
    let snapshotsGib: Double
    let downloadsGib: Double
    let exportsGib: Double
    let leftoversGib: Double
    let cleanableGib: Double
    let freeGib: Double
}

struct Snapshot: Codable, Identifiable, Hashable {
    let id: String
    let label: String
    let created: Double
    let auto: Bool
    let sizeGib: Double
    var date: Date { Date(timeIntervalSince1970: created) }
}

struct SnapshotList: Codable { let snapshots: [Snapshot] }

struct PortInfo: Codable, Identifiable, Hashable {
    var id: Int { port }
    let port: Int
    let address: String
    let process: String
}

struct PortList: Codable { let ports: [PortInfo] }

struct When: Codable, Hashable {
    var type: String  // "once" | "daily"
    var at: String?
    var time: String?
    var days: [Int]?
    var tz: String?
}

struct Schedule: Codable, Identifiable, Hashable {
    let id: String
    let action: String
    let vm: String
    let when: When
    let spec: VMSpec?
    let label: String?
    let enabled: Bool
    let lastRun: Double?
}

struct ScheduleList: Codable { let schedules: [Schedule] }

struct ScheduleRequest: Codable {
    let action: String
    let vm: String
    let when: When
    let spec: VMSpec?
}

struct KeepAwakeRequest: Codable { let keepAwake: Bool }

enum VMName {
    /// Mirrors the agent's rule so the form can warn before sending.
    static func isValid(_ s: String) -> Bool {
        let reserved: Set<String> = ["default", "all", "host", "localhost"]
        guard !reserved.contains(s) else { return false }
        return s.range(of: #"^[a-z]([a-z0-9-]{0,30}[a-z0-9])?$"#, options: .regularExpression) != nil
    }
}

extension Schedule {
    var summary: String {
        var what: String
        switch action {
        case "create":
            if let s = spec {
                what = "Create \(vm) (\(s.cpus) CPU, \(s.memoryGib.gb) RAM, \(s.diskGib) GB disk)"
            } else {
                what = "Create \(vm)"
            }
        case "update":
            what = vm == "all" ? "Install updates on all VMs" : "Install updates on \(vm)"
        default:
            what = "\(action.capitalized) \(vm)"
        }
        return what
    }

    var whenText: String {
        if when.type == "once", let at = when.at,
           let date = ISO8601DateFormatter.plain.date(from: at) ?? ISO8601DateFormatter.flexible.date(from: at) {
            return "Once, " + date.formatted(date: .abbreviated, time: .shortened) + (enabled ? "" : " (done)")
        }
        let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        let days = when.days ?? Array(0..<7)
        let dayText: String
        switch Set(days) {
        case Set(0..<7): dayText = "every day"
        case Set(0..<5): dayText = "weekdays"
        case Set([5, 6]): dayText = "weekends"
        default: dayText = days.sorted().map { names[$0] }.joined(separator: ", ")
        }
        return "\(when.time ?? "") \(dayText)"
    }
}

extension Double {
    var gb: String {
        self == rounded() ? "\(Int(self)) GB" : String(format: "%.1f GB", self)
    }
}

extension ISO8601DateFormatter {
    static let flexible: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let plain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
}

extension Color {
    /// "#RRGGBB" -> Color (falls back to gray).
    init(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = Int(h, radix: 16) else { self = .gray; return }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }
}
