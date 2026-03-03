import SwiftUI

struct PlaceholderCard: View {
    @State private var scanLineY: CGFloat = 0
    @State private var glowPulse = false

    var body: some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Theme.card)
                .background(.ultraThinMaterial.opacity(0.3))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay {
                    // Animated scan line
                    Rectangle()
                        .fill(
                            LinearGradient(
                                colors: [.clear, Theme.cyan.opacity(0.4), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(height: 2)
                        .offset(y: scanLineY - geo.size.height / 2)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Theme.neonBorder, lineWidth: 1)
                }
                .overlay {
                    VStack(spacing: 12) {
                        Image(systemName: "doc.text.viewfinder")
                            .font(.system(size: 40, weight: .light))
                            .foregroundStyle(Theme.cyan)
                            .neonGlow(Theme.cyan, radius: glowPulse ? 10 : 4)

                        Text(L10n.t("placeholder"))
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.muted)
                    }
                }
                .shadow(color: Theme.cyan.opacity(0.15), radius: 12)
                .onAppear {
                    withAnimation(.easeInOut(duration: 2.5).repeatForever(autoreverses: true)) {
                        scanLineY = geo.size.height
                    }
                    withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) {
                        glowPulse = true
                    }
                }
        }
    }
}
