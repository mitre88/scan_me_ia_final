import SwiftUI

struct CropperView: View {
    let image: UIImage
    @Binding var selection: CGRect
    @GestureState private var drag: DragGesture.Value?

    var body: some View {
        GeometryReader { proxy in
            let photo = CropGeometry.aspectFit(image.size, in: proxy.size)
            let active = preview(in: photo)
            let rect = CropGeometry.frame(active, in: photo)
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: photo.width, height: photo.height)
                    .position(x: photo.midX, y: photo.midY)
                Path { path in
                    path.addRect(photo)
                    path.addRect(rect)
                }
                .fill(.black.opacity(0.55), style: FillStyle(eoFill: true))
                Path(rect).stroke(.black, lineWidth: 3)
                Path(rect).stroke(.white, lineWidth: 1)
                ForEach(CropGeometry.Handle.allCases.filter { $0 != .move }, id: \.self) { handle in
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(.black, lineWidth: 2))
                        .frame(width: 18, height: 18)
                        .position(handle.point(in: rect))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .updating($drag) { value, state, _ in state = value }
                .onEnded { selection = updated($0, photo: photo) })
            .accessibilityRepresentation {
                adjustment("crop.left", selection.minX, .topLeft, horizontal: true, size: photo.size)
                adjustment("crop.right", selection.maxX, .bottomRight, horizontal: true, size: photo.size)
                adjustment("crop.top", selection.minY, .topLeft, horizontal: false, size: photo.size)
                adjustment("crop.bottom", selection.maxY, .bottomRight, horizontal: false, size: photo.size)
            }
        }
        .padding(22)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 20))
    }

    private func preview(in photo: CGRect) -> CGRect {
        drag.map { updated($0, photo: photo) } ?? selection
    }

    private func updated(_ gesture: DragGesture.Value, photo: CGRect) -> CGRect {
        let rect = CropGeometry.frame(selection, in: photo)
        let start = gesture.startLocation
        let handle = CropGeometry.Handle.allCases.first { handle in
            let p = handle.point(in: rect)
            return handle != .move && abs(p.x - start.x) <= 22 && abs(p.y - start.y) <= 22
        }
        guard handle != nil || rect.contains(start) else { return selection }
        return CropGeometry.drag(selection, handle: handle ?? .move, by: gesture.translation, in: photo.size)
    }

    private func adjustment(_ key: String, _ value: CGFloat, _ handle: CropGeometry.Handle,
                            horizontal: Bool, size: CGSize) -> some View {
        Text(L10n.t(key))
            .accessibilityValue(Text(Double(value), format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                let step: CGFloat = direction == .increment ? 0.02 : -0.02
                let delta = CGSize(width: horizontal ? size.width * step : 0,
                                   height: horizontal ? 0 : size.height * step)
                selection = CropGeometry.drag(selection, handle: handle, by: delta, in: size)
            }
    }
}
