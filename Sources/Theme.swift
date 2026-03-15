import SwiftUI

enum Theme {
    static let background = Color(red: 0.96, green: 0.96, blue: 0.95)
    static let backgroundAlt = Color(red: 0.92, green: 0.92, blue: 0.90)
    static let surface = Color.white
    static let surfaceStrong = Color.white
    static let ink = Color.black
    static let muted = Color.black.opacity(0.58)
    static let border = Color.black.opacity(0.12)
    static let accentStrong = Color.black
}

enum AppMotion {
    static let quickSpring = Animation.spring(response: 0.28, dampingFraction: 0.86)
    static let softSpring = Animation.spring(response: 0.46, dampingFraction: 0.9)
}

struct PrimaryFillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .default).weight(.semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(configuration.isPressed ? 0.78 : 0.92))
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(AppMotion.quickSpring, value: configuration.isPressed)
    }
}

struct SecondarySoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, design: .default).weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.88 : 0.94))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(AppMotion.quickSpring, value: configuration.isPressed)
    }
}

private struct StagedEntranceModifier: ViewModifier {
    let show: Bool
    let index: Int

    func body(content: Content) -> some View {
        content
            .opacity(show ? 1 : 0)
            .offset(y: show ? 0 : 18)
            .animation(AppMotion.softSpring.delay(Double(index) * 0.04), value: show)
    }
}

extension View {
    func stagedEntrance(_ show: Bool, index: Int) -> some View {
        modifier(StagedEntranceModifier(show: show, index: index))
    }

    func scanScreen() -> some View {
        background(
            LinearGradient(
                colors: [Theme.background, Theme.backgroundAlt],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .foregroundStyle(Theme.ink)
    }

    func scanCard(cornerRadius: CGFloat = 24) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 16, x: 0, y: 8)
    }
}
