import SwiftUI

/// A VM that's being made but doesn't exist on the host yet: downloading its image, or
/// unpacking and checking an imported disk. Shows what's happening so it never looks idle.
struct UpcomingVMRow: View {
    let name: String
    let job: Job

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small).frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.body.weight(.semibold))
                    Text(job.action == "import" ? "Importing…" : "Creating…")
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.blue.opacity(0.2)))
                        .foregroundStyle(.blue)
                }
                Text([job.step ?? (job.state == "queued" ? "Waiting to start" : "Getting ready"), job.elapsed]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let pct = percent {
                    ProgressView(value: pct).progressViewStyle(.linear).frame(maxWidth: 220)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    /// "Downloading Kali Linux: 42% of 217 MB" -> 0.42
    private var percent: Double? {
        guard let step = job.step, let r = step.range(of: #"(\d{1,3})%"#, options: .regularExpression) else { return nil }
        return Double(step[r].dropLast()).map { min(1, $0 / 100) }
    }
}
