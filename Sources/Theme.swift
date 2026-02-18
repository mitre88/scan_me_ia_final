import SwiftUI

enum Theme {
    static let bg = Color.white
    static let ink = Color.black
    static let muted = Color.black.opacity(0.6)
    static let card = Color.white
    static let border = Color.black.opacity(0.12)
}

extension View {
    func scanScreen() -> some View {
        self
            .background(Theme.bg)
            .foregroundStyle(Theme.ink)
            .tint(Theme.ink)
    }
}
