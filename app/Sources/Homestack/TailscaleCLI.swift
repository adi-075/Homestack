import Foundation

/// Reads `tailscale status --json` to find the host Mac's Tailscale name.
/// Read-only: Homestack never changes Tailscale's settings.
enum TailscaleCLI {
    static let candidates = [
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale",  // App Store and standalone app
        "/opt/homebrew/bin/tailscale",
        "/usr/local/bin/tailscale",
    ]

    static var executable: String? { candidates.first { FileManager.default.isExecutableFile(atPath: $0) } }
    static var isInstalled: Bool { executable != nil }

    struct Peer {
        let hostName: String
        let dnsName: String   // e.g. my-mac.tail1234.ts.net
        let os: String
        let online: Bool
    }

    static func peers() -> [Peer] {
        guard let exe = executable else { return [] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["status", "--json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let peerMap = json["Peer"] as? [String: [String: Any]] else { return [] }
        return peerMap.values.compactMap { d in
            guard let dns = d["DNSName"] as? String, !dns.isEmpty else { return nil }
            return Peer(hostName: d["HostName"] as? String ?? "",
                        dnsName: dns.hasSuffix(".") ? String(dns.dropLast()) : dns,
                        os: d["OS"] as? String ?? "",
                        online: d["Online"] as? Bool ?? false)
        }
    }

    /// Best guess for the host Mac: same name as its home-network name, else the only other Mac online.
    static func findHost(near lanHost: String) -> String? {
        let all = peers()
        let base = lanHost.lowercased()
            .replacingOccurrences(of: ".local", with: "")
            .replacingOccurrences(of: " ", with: "-")
        if !base.isEmpty, let match = all.first(where: {
            $0.hostName.lowercased().replacingOccurrences(of: " ", with: "-") == base
                || $0.dnsName.lowercased().split(separator: ".").first.map(String.init) == base
        }) {
            return match.dnsName
        }
        let macs = all.filter { $0.os.lowercased() == "macos" && $0.online }
        return macs.count == 1 ? macs[0].dnsName : nil
    }
}
