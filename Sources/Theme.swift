import SwiftUI

enum Theme {
    // Backgrounds
    static let bg = Color(red: 0.05, green: 0.05, blue: 0.05)           // #0D0D0D
    static let bgDeep = Color(red: 0.10, green: 0.10, blue: 0.18)       // #1A1A2E
    static let card = Color.white.opacity(0.06)

    // Text
    static let ink = Color.white
    static let muted = Color.white.opacity(0.5)

    // Neon accents
    static let cyan = Color(red: 0, green: 0.96, blue: 1)               // #00F5FF
    static let neonGreen = Color(red: 0.22, green: 1, blue: 0.08)       // #39FF14
    static let purple = Color(red: 0.75, green: 0.25, blue: 0.75)       // #BF40BF

    // Borders
    static let border = Color.white.opacity(0.10)
    static let neonBorder = cyan.opacity(0.5)

    // Gradient backgrounds
    static var bgGradient: LinearGradient {
        LinearGradient(
            colors: [bg, bgDeep, bg],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Glow modifier
struct NeonGlow: ViewModifier {
    var color: Color
    var radius: CGFloat

    func body(content: Content) -> some View {
        content
            .shadow(color: color.opacity(0.6), radius: radius)
            .shadow(color: color.opacity(0.3), radius: radius * 2)
    }
}

extension View {
    func neonGlow(_ color: Color = Theme.cyan, radius: CGFloat = 6) -> some View {
        modifier(NeonGlow(color: color, radius: radius))
    }

    func glassCard(borderColor: Color = Theme.neonBorder) -> some View {
        self
            .background(.ultraThinMaterial.opacity(0.4))
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(borderColor, lineWidth: 1)
            }
            .shadow(color: borderColor.opacity(0.3), radius: 8)
    }

    func scanScreen() -> some View {
        self
            .background(Theme.bgGradient.ignoresSafeArea())
            .foregroundStyle(Theme.ink)
            .tint(Theme.cyan)
    }
}
