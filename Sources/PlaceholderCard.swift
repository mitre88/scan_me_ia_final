import SwiftUI

struct PlaceholderCard: View {
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "doc.viewfinder")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(Theme.ink)

            Text(L10n.t("placeholder"))
                .font(.system(size: 18, weight: .bold, design: .default))
                .foregroundStyle(Theme.ink)

            Text(L10n.t("placeholder.hint"))
                .font(.system(.subheadline, design: .default))
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(style: StrokeStyle(lineWidth: 1.4, dash: [6, 6]))
                .foregroundStyle(Theme.border)
        )
        .scanCard(cornerRadius: 24)
    }
}
