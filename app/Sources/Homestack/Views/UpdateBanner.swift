import SwiftUI

/// "Update available" row for the menus. Shows only when GitHub has newer changes.
struct UpdateBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let u = state.update {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                Text(u.behindBy == 1 ? "Update available (1 change)" : "Update available (\(u.behindBy) changes)")
                    .font(.caption)
                Spacer()
                Button("Update") { state.installUpdate() }
                    .controlSize(.small)
            }
            .help(u.summary)
        }
    }
}
