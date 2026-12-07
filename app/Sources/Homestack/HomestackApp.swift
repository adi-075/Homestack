import SwiftUI

@main
struct HomestackApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        // The menu bar item comes first so no window opens at launch.
        MenuBarExtra {
            // Same menu whether VMs run on this Mac or another one.
            MenuView().environmentObject(state)
        } label: {
            let running = state.vms.filter(\.isRunning).count
            Image(systemName: state.lastError == nil ? "server.rack" : "exclamationmark.triangle")
            if running > 0 { Text("\(running)") }
        }
        .menuBarExtraStyle(.window)

        Window("New VM", id: "create") {
            CreateVMView().environmentObject(state)
        }
        .windowResizability(.contentMinSize)

        Window("Schedules", id: "schedules") {
            SchedulesView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Welcome to Homestack", id: "tour") {
            TourView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Host Tools", id: "host") {
            HostMenuView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Resource Monitor", id: "monitor") {
            MonitorView().environmentObject(state)
        }
        .defaultSize(width: 640, height: 520)

        Window("Snapshots", id: "snapshots") {
            SnapshotsView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Open Ports", id: "ports") {
            PortsView().environmentObject(state)
        }
        .windowResizability(.contentSize)

        Window("Homestack Settings", id: "settings") {
            SettingsView().environmentObject(state)
        }
        .windowResizability(.contentSize)
    }
}
