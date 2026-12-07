import AppKit
import Foundation

/// Tells you when GitHub's `main` has changes this Mac doesn't have, and updates on your OK.
///
/// - `scripts/bundle.sh` stamps the app with the commit it was built from and the folder it came from.
/// - The app asks GitHub how far `main` is ahead of that commit (an anonymous, read-only request).
/// - "Update" opens Terminal and runs that folder's `./update.sh`, so you see every step and type
///   your password yourself when the host Mac's part needs it. The app never gets admin rights.
enum UpdateChecker {
    static let repo = "adi-075/Homestack"
    /// How often to look while the app is running.
    static let interval: TimeInterval = 6 * 3600

    /// Commit this app was built from (40 hex chars), stamped by scripts/bundle.sh.
    static var builtCommit: String? {
        guard let c = info("HomestackCommit"), c.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil
        else { return nil }
        return c
    }
    /// The Homestack folder this app was built from.
    static var sourceDir: String? { info("HomestackSource") }
    /// Builds made without bundle.sh (e.g. `swift run`) can't update themselves.
    static var isAvailable: Bool { builtCommit != nil && sourceDir != nil }

    private static func info(_ key: String) -> String? {
        guard let v = Bundle.main.object(forInfoDictionaryKey: key) as? String, !v.isEmpty else { return nil }
        return v
    }

    struct Status: Equatable {
        let behindBy: Int      // commits on main that this build doesn't have
        let latest: String     // newest commit on main
        let summary: String    // its first line
    }

    /// nil: couldn't tell (offline, rate-limited, or built from a commit GitHub doesn't have).
    static func check() async -> Status? {
        guard let commit = builtCommit,
              let url = URL(string: "https://api.github.com/repos/\(repo)/compare/\(commit)...main") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let reply = try? await URLSession.shared.data(for: req),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let data = reply.0
        struct Compare: Codable {
            let aheadBy: Int
            let commits: [C]
            struct C: Codable { let sha: String; let commit: M }
            struct M: Codable { let message: String }
        }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        guard let c = try? d.decode(Compare.self, from: data) else { return nil }
        let last = c.commits.last
        return Status(behindBy: c.aheadBy, latest: last?.sha ?? commit,
                      summary: last.map { String($0.commit.message.split(separator: "\n").first ?? "") } ?? "")
    }

    /// Opens Terminal and runs update.sh there. update.sh quits and reopens Homestack itself.
    static func runUpdate() throws {
        guard let dir = sourceDir else {
            throw APIError(message: "This build doesn't know its Homestack folder. Run ./update.sh there once.")
        }
        let script = URL(fileURLWithPath: dir).appendingPathComponent("update.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path) else {
            throw APIError(message: "Can't find \(script.path). Run ./update.sh in your Homestack folder.")
        }
        // A .command file opens in Terminal without asking for Automation permission.
        // It lives in your private temp folder and only runs the update script.
        let cmd = FileManager.default.temporaryDirectory
            .appendingPathComponent("homestack-update-\(UUID().uuidString).command")
        let body = """
        #!/bin/bash
        rm -f "$0"
        clear
        echo "Updating Homestack from github.com/\(repo)"
        \(quote(script.path))
        echo
        read -n1 -s -p "Done. Press any key to close this window."

        """
        try body.write(to: cmd, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cmd.path)
        guard NSWorkspace.shared.open(cmd) else {
            throw APIError(message: "Couldn't open Terminal. Run ./update.sh in \(dir).")
        }
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
