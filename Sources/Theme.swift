import SwiftUI

enum Theme {
    static let paper = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? .black : UIColor(red: 0.965, green: 0.962, blue: 0.948, alpha: 1)
    })
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color(uiColor: .label)
    static let muted = Color(uiColor: .label).opacity(0.72)
    static let border = Color(uiColor: .separator)
}

struct PrimaryFillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Color(uiColor: .systemBackground))
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minWidth: 44, minHeight: 52)
            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct SecondarySoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(minWidth: 44, minHeight: 48)
            .scanCard(cornerRadius: 16)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

extension View {
    func scanCard(cornerRadius: CGFloat = 20) -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.border, lineWidth: 0.5))
    }
}
