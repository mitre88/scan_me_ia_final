import SwiftUI

struct PlaceholderCard: View {
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "doc.viewfinder")
                .resizable()
                .scaledToFit()
                .fontWeight(.light)
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text(L10n.t("placeholder"))
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.t("start.hint"))
                    .font(.body)
                    .foregroundStyle(Theme.muted)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 380)
    }
}
