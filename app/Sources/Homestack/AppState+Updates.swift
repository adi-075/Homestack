import AppKit
import Foundation

/// Update checks: on launch, every few hours, and when you open the menu (at most hourly).
/// When `main` on GitHub gets new commits, ask once per new commit; the menu keeps a reminder.
extension AppState {
    func startUpdateChecks() {
        updateLoop?.cancel()
        guard UpdateChecker.isAvailable, autoCheckUpdates else { return }
        updateLoop = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)  // let the app settle first
            while !Task.isCancelled {
                await self?.checkForUpdates()
                try? await Task.sleep(nanoseconds: UInt64(UpdateChecker.interval * 1_000_000_000))
            }
        }
    }

    /// `manual`: from "Check for updates"; always says what it found.
    func checkForUpdates(manual: Bool = false) async {
        guard UpdateChecker.isAvailable else {
            if manual { alert("Updates need a build made by update.sh or bundle.sh.",
                              "Run ./update.sh in your Homestack folder once. After that, Homestack checks by itself.") }
            return
        }
        lastUpdateCheck = Date()
        guard let s = await UpdateChecker.check() else {
            if manual { alert("Couldn't check for updates.", "GitHub didn't answer. Try again later.") }
            return
        }
        update = s.behindBy > 0 ? s : nil
        guard let u = update else {
            if manual { alert("Homestack is up to date.", "") }
            return
        }
        let asked = UserDefaults.standard.string(forKey: "updatePromptedFor")
        if manual || asked != u.latest {
            UserDefaults.standard.set(u.latest, forKey: "updatePromptedFor")
            promptUpdate(u)
        }
    }

    func promptUpdate(_ u: UpdateChecker.Status) {
        let a = NSAlert()
        a.messageText = "Homestack update available"
        let changes = u.behindBy == 1 ? "1 new change" : "\(u.behindBy) new changes"
        a.informativeText = "\(changes) on GitHub" + (u.summary.isEmpty ? "." : ", latest: \"\(u.summary)\".")
            + "\n\nUpdating opens Terminal and runs update.sh. Your VMs keep running."
            + (isHost ? " This Mac runs your VMs, so it will ask for your password." : "")
        a.addButton(withTitle: "Update Now")
        a.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn { installUpdate() }
    }

    func installUpdate() {
        do { try UpdateChecker.runUpdate() } catch { lastError = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
