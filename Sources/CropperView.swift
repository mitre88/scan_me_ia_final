import SwiftUI

struct CropperView: View {
    let image: UIImage
    let onCrop: (UIImage) -> Void

    @State private var cropRect: CGRect = .init(x: 60, y: 40, width: 220, height: 160)
    @GestureState private var dragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .clipped()

                // Dark overlay outside crop
                Rectangle()
                    .fill(Color.black.opacity(0.5))
                    .reverseMask {
                        Rectangle()
                            .frame(width: cropRect.width, height: cropRect.height)
                            .position(x: cropRect.midX, y: cropRect.midY)
                    }

                // Neon crop border
                Rectangle()
                    .path(in: cropRect)
                    .stroke(Theme.cyan, lineWidth: 2)
                    .neonGlow(Theme.cyan, radius: 6)

                // Corner handles
                ForEach(corners(of: cropRect), id: \.x) { pt in
                    Circle()
                        .fill(Theme.cyan)
                        .frame(width: 10, height: 10)
                        .neonGlow(Theme.cyan, radius: 4)
                        .position(pt)
                }

                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            if let cropped = image.cropped(to: cropRect, in: size) {
                                onCrop(cropped)
                            }
                        } label: {
                            Text(L10n.t("action.crop"))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 24)
                                .padding(.vertical, 10)
                                .foregroundStyle(Theme.bg)
                                .background(Theme.neonGreen)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .neonGlow(Theme.neonGreen, radius: 6)
                        }
                        Spacer()
                    }
                }
                .padding(.bottom, 10)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .updating($dragOffset) { value, state, _ in
                        state = value.translation
                    }
                    .onEnded { value in
                        cropRect = cropRect.offsetBy(dx: value.translation.width, dy: value.translation.height)
                        cropRect = cropRect.clamped(to: CGRect(origin: .zero, size: size))
                    }
            )
        }
        .glassCard(borderColor: Theme.cyan.opacity(0.3))
    }

    private func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }
}

// MARK: - Reverse mask for dark overlay
extension View {
    func reverseMask<Mask: View>(@ViewBuilder _ mask: () -> Mask) -> some View {
        self.mask(
            ZStack {
                Rectangle()
                mask()
                    .blendMode(.destinationOut)
            }
            .compositingGroup()
        )
    }
}

private extension UIImage {
    func cropped(to rect: CGRect, in container: CGSize) -> UIImage? {
        guard let cg = self.cgImage else { return nil }
        let imageSize = self.size
        let scaleX = imageSize.width / container.width
        let scaleY = imageSize.height / container.height

        let scaled = CGRect(
            x: rect.origin.x * scaleX,
            y: rect.origin.y * scaleY,
            width: rect.size.width * scaleX,
            height: rect.size.height * scaleY
        )

        guard let out = cg.cropping(to: scaled) else { return nil }
        return UIImage(cgImage: out)
    }
}

private extension CGRect {
    func clamped(to bounds: CGRect) -> CGRect {
        var r = self
        if r.minX < bounds.minX { r.origin.x = bounds.minX }
        if r.minY < bounds.minY { r.origin.y = bounds.minY }
        if r.maxX > bounds.maxX { r.origin.x = bounds.maxX - r.width }
        if r.maxY > bounds.maxY { r.origin.y = bounds.maxY - r.height }
        return r
    }
}
