import SwiftUI

@main
struct HomestackApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        // The menu bar item comes first so no window opens at launch.
        MenuBarExtra {
            // On the host Mac itself: the host's own management menu.
            if state.isHost {
                HostMenuView().environmentObject(state)
            } else {
                MenuView().environmentObject(state)
            }
        } label: {
            let running = state.vms.filter(\.isRunning).count
            Image(systemName: state.lastError == nil ? "server.rack" : "exclamationmark.triangle")
            if running > 0 { Text("\(running)") }
        }
        .menuBarExtraStyle(.window)

        Window("New VM", id: "create") {
            CreateVMView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Schedules", id: "schedules") {
            SchedulesView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Welcome to Homestack", id: "tour") {
            TourView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Homestack Settings", id: "settings") {
            SettingsView().environmentObject(state)
        }
        .windowResizability(.contentSize)
    }
}
