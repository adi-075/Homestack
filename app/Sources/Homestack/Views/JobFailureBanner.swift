import SwiftUI

/// A failed job (e.g. "Couldn't create ubu…"). Stays until you close it, so it can't flash by.
struct JobFailureBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let msg = state.jobFailure {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                Text(msg)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button { state.jobFailure = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
            }
        }
    }
}
