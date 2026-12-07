import AppKit
import CryptoKit
import Foundation
import Network

// MARK: - Feature switches

/// Tailscale is on. WireGuard and custom SSH hosts are built but not tested enough to ship yet,
/// so they show as "coming soon".
enum Features {
    static let wireguard = false
    static let customHost = false
}

// MARK: - Connection modes

enum ConnectionMode: String, CaseIterable, Identifiable {
    case home, wireguard, tailscale, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "Only at home"
        case .wireguard: return "Anywhere, with WireGuard"
        case .tailscale: return "Anywhere, with Tailscale"
        case .custom: return "My own SSH host"
        }
    }

    var detail: String {
        switch self {
        case .home:
            return "Simplest. Works on your home Wi-Fi only. Nothing is opened to the internet."
        case .wireguard:
            return "Recommended if you work outside. Talks straight to your host Mac, no other servers. "
                + "Needs one port forward on your home router. Invisible to internet scanners."
        case .tailscale:
            return "Reach your host Mac from anywhere, with no router changes. Tailscale's servers help your "
                + "Macs find each other; your traffic stays encrypted end to end. At home, Homestack still "
                + "connects directly. Homestack uses normal SSH, not the Tailscale SSH feature."
        case .custom:
            return "For power users: use a host from your own ~/.ssh/config."
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house"
        case .wireguard: return "lock.shield"
        case .tailscale: return "network"
        case .custom: return "terminal"
        }
    }

    static var tourChoices: [ConnectionMode] { [.home, .tailscale, .wireguard] }

    /// Modes people can pick right now.
    var isAvailable: Bool {
        switch self {
        case .home, .tailscale: return true
        case .wireguard: return Features.wireguard
        case .custom: return Features.customHost
        }
    }
}

// MARK: - Pairing code from the host Mac

/// `hs1:<base64 JSON>` printed by setup-host.sh. Contains no secrets.
struct PairingInfo: Codable, Equatable {
    struct WG: Codable, Equatable {
        let pub: String
        let port: Int
        let server: String
        let client: String
    }

    let v: Int
    let mode: String
    let lan: String
    let hostkey: String
    let wg: WG?

    static func parse(_ raw: String) throws -> PairingInfo {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("hs1:"), let data = Data(base64Encoded: String(code.dropFirst(4))) else {
            throw APIError(message: "That isn't a Homestack pairing code. It starts with hs1:")
        }
        let info: PairingInfo
        do { info = try JSONDecoder().decode(PairingInfo.self, from: data) } catch {
            throw APIError(message: "The pairing code looks cut off. Copy the whole line.")
        }
        guard TunnelManager.isSafeHost(info.lan) else { throw APIError(message: "Bad host Mac name in the code.") }
        guard info.hostkey.range(of: #"^ssh-ed25519 [A-Za-z0-9+/]+={0,2}$"#, options: .regularExpression) != nil else {
            throw APIError(message: "The host Mac's SSH key is missing from the code.")
        }
        if let wg = info.wg {
            guard WireGuardKeys.isValidKey(wg.pub), (1...65535).contains(wg.port), wg.server == "10.66.0.1" else {
                throw APIError(message: "The WireGuard part of the code is invalid.")
            }
        }
        return info
    }
}

// MARK: - Secrets made on this client Mac

enum Credentials {
    static var sshKey: URL { AppFiles.file("id_ed25519") }
    static var sshPubKey: URL { AppFiles.file("id_ed25519.pub") }

    /// Creates (once) an SSH key only Homestack uses. Returns the public key line.
    static func ensureSSHKey() throws -> String {
        if let pub = try? String(contentsOf: sshPubKey), FileManager.default.fileExists(atPath: sshKey.path) {
            return pub.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "homestack-client",
                       "-f", sshKey.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let pub = try? String(contentsOf: sshPubKey) else {
            throw APIError(message: "Couldn't create an SSH key (ssh-keygen failed).")
        }
        return pub.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Creates (once) the agent token. Only its SHA-256 ever goes to the host Mac.
    static func ensureToken() -> String {
        if let t = Keychain.readToken() { return t }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = "hs_" + Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        Keychain.saveToken(t)
        return t
    }

    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - WireGuard

enum WireGuardKeys {
    /// Private key stays in the Keychain; returns the public key.
    static func ensureKeyPair() -> String {
        if let saved = Keychain.read(Keychain.wireGuardAccount),
           let data = Data(base64Encoded: saved),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) {
            return key.publicKey.rawRepresentation.base64EncodedString()
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        Keychain.save(key.rawRepresentation.base64EncodedString(), account: Keychain.wireGuardAccount)
        return key.publicKey.rawRepresentation.base64EncodedString()
    }

    static var privateKey: String? { Keychain.read(Keychain.wireGuardAccount) }

    static func isValidKey(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$"#, options: .regularExpression) != nil
    }

    /// Endpoint the client Mac dials: your home's public IP or a name your router gives you.
    static func isValidEndpoint(_ s: String) -> Bool {
        TunnelManager.isSafeHost(s) && !s.contains("@") && !s.contains(":")
    }

    /// Tunnel file for the free WireGuard app. Only the host Mac is routed (split tunnel).
    static func clientConfig(serverPub: String, endpoint: String, port: Int) -> String? {
        guard let priv = privateKey, isValidKey(serverPub), isValidEndpoint(endpoint) else { return nil }
        return """
        [Interface]
        PrivateKey = \(priv)
        Address = 10.66.0.2/32

        [Peer]
        # Your host Mac (Homestack)
        PublicKey = \(serverPub)
        AllowedIPs = 10.66.0.1/32
        Endpoint = \(endpoint):\(port)
        PersistentKeepalive = 25

        """
    }

    static var exportURL: URL { AppFiles.file("Homestack.conf") }

    /// Writes the tunnel file (mode 600) and shows it in Finder for importing.
    static func export(serverPub: String, endpoint: String, port: Int) throws {
        guard let text = clientConfig(serverPub: serverPub, endpoint: endpoint, port: port) else {
            throw APIError(message: "Check your home address. Use an IP or a name like myhome.example.net.")
        }
        try text.write(to: exportURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: exportURL.path)
        NSWorkspace.shared.activateFileViewerSelecting([exportURL])
    }

    /// The file holds a private key; remove it once WireGuard has imported it.
    static func deleteExport() {
        try? FileManager.default.removeItem(at: exportURL)
    }

    static var appInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.wireguard.macos") != nil
    }

    static let appStoreURL = URL(string: "https://apps.apple.com/app/wireguard/id1451685025")!
}

// MARK: - Reachability

enum Reach {
    /// Quick TCP check, e.g. "is the host Mac's SSH answering on the home network?"
    static func canConnect(host: String, port: UInt16, timeout: Double = 1.5) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        return await withCheckedContinuation { cont in
            let once = OnceFlag()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.set() { cont.resume(returning: true) }
                    conn.cancel()
                case .failed, .cancelled, .waiting:
                    if once.set() { cont.resume(returning: false) }
                    conn.cancel()
                default: break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if once.set() { cont.resume(returning: false) }
                conn.cancel()
            }
        }
    }
}

final class OnceFlag: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    /// Returns true the first time only.
    func set() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
