import SwiftUI

struct CropperView: View {
    let image: UIImage
    let onCrop: (UIImage) -> Void

    @State private var cropRect: CGRect = .init(x: 48, y: 30, width: 240, height: 220)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                let size = geo.size

                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .clipped()

                Rectangle()
                    .fill(Color.black.opacity(0.42))
                    .reverseMask {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .frame(width: cropRect.width, height: cropRect.height)
                            .position(x: cropRect.midX, y: cropRect.midY)
                    }

                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .path(in: cropRect)
                    .stroke(Color.white, lineWidth: 2)

                VStack {
                    Spacer()
                    Button {
                        if let cropped = image.cropped(to: cropRect, in: size) {
                            onCrop(cropped)
                        }
                    } label: {
                        Text(L10n.t("action.crop"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryFillButtonStyle())
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        cropRect = cropRect
                            .offsetBy(dx: value.translation.width, dy: value.translation.height)
                            .clamped(to: CGRect(origin: .zero, size: geo.size))
                    }
            )
        }
        .scanCard(cornerRadius: 20)
    }
}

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
        guard let cg = cgImage else { return nil }
        let imageSize = size
        let scaleX = imageSize.width / container.width
        let scaleY = imageSize.height / container.height

        let scaled = CGRect(
            x: rect.origin.x * scaleX,
            y: rect.origin.y * scaleY,
            width: rect.size.width * scaleX,
            height: rect.size.height * scaleY
        ).integral

        guard let out = cg.cropping(to: scaled) else { return nil }
        return UIImage(cgImage: out)
    }
}

private extension CGRect {
    func clamped(to bounds: CGRect) -> CGRect {
        var rect = self
        if rect.minX < bounds.minX { rect.origin.x = bounds.minX }
        if rect.minY < bounds.minY { rect.origin.y = bounds.minY }
        if rect.maxX > bounds.maxX { rect.origin.x = bounds.maxX - rect.width }
        if rect.maxY > bounds.maxY { rect.origin.y = bounds.maxY - rect.height }
        return rect
    }
}
