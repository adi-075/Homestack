import Foundation

/// PLACEHOLDER: automatic updates from GitHub Releases. Not active yet.
///
/// Today updates are manual (`./update.sh` on each Mac). When this is turned on, the plan is
/// (see docs/UPDATES.md):
///   1. Once a day, while the menu is open, ask GitHub for the latest release.
///   2. If it's newer, show "Update available" in the menu.
///   3. On click: download the release asset, check its SHA-256 and signature,
///      replace the app, relaunch, and tell the host Mac to run `install.sh --update`.
/// Nothing here runs until `repo` is set and `isEnabled` is true.
enum UpdateChecker {
    /// Where releases come from. Checking stays off until `isEnabled` is true.
    static let repo: String? = "adi-075/Homestack"
    static let isEnabled = false

    struct Release: Codable {
        let tagName: String
        let htmlUrl: String
        let assets: [Asset]

        struct Asset: Codable {
            let name: String
            let browserDownloadUrl: String
        }
    }

    /// Latest published release, or nil while disabled.
    static func latestRelease() async throws -> Release? {
        guard isEnabled, let repo, let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: req)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Release.self, from: data)
    }

    /// "v0.5.0" vs "0.4.1" -> true.
    static func isNewer(_ tag: String, than current: String) -> Bool {
        let a = tag.trimmingCharacters(in: CharacterSet(charactersIn: "v")).split(separator: ".").compactMap { Int($0) }
        let b = current.split(separator: ".").compactMap { Int($0) }
        return b.lexicographicallyPrecedes(a)
    }

    /// Future: download, verify (SHA-256 + signature), install, relaunch.
    static func install(_ release: Release) async throws {
        throw APIError(message: "Automatic updates aren't available yet. Run ./update.sh for now.")
    }
}
