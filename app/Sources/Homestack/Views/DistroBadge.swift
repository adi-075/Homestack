import SwiftUI

/// A small coloured badge per distro. Simple letters, not official logos (those are
/// trademarks; a distro's own artwork can be added here if its policy allows).
struct DistroBadge: View {
    let distro: DistroInfo?
    var desktop = false
    var dimmed = false
    var size: CGFloat = 24

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: size * 0.28)
                .fill(Color(hex: distro?.color ?? "#8E8E93").opacity(dimmed ? 0.45 : 1))
                .frame(width: size, height: size)
                .overlay(
                    Text(distro?.badge ?? "?")
                        .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
            if desktop {
                Image(systemName: "display")
                    .font(.system(size: size * 0.32, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(2)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .offset(x: 4, y: 4)
            }
        }
        .help((distro?.name ?? "Linux") + (desktop ? " desktop" : " server"))
    }
}
