import SwiftUI
import UIKit

/// The picker dismisses before decoding finishes. Only the latest selection may update the editor.
@MainActor
final class PhotoSelection {
    private var generation: UInt64 = 0

    func invalidate() { generation &+= 1 }

    func handler(_ deliver: @escaping @MainActor (UIImage?) -> Void) -> @MainActor (UIImage?) -> Void {
        let request = generation
        return { [weak self] image in
            guard let self, self.generation == request else { return }
            self.invalidate()
            deliver(image)
        }
    }
}

struct ImagePicker: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onImage: @MainActor (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = sourceType
        picker.delegate = context.coordinator
        picker.allowsEditing = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ImagePicker
        init(_ parent: ImagePicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let imageURL = info[.imageURL] as? URL
            let original = info[.originalImage] as? UIImage
            let callback = parent.onImage

            picker.dismiss(animated: true)

            Task { @MainActor in
                let prepared = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    autoreleasepool {
                        if let imageURL,
                           let downsampled = DocumentImagePipeline.loadDownsampledImage(from: imageURL) {
                            return downsampled
                        }
                        guard let original else { return nil }
                        return DocumentImagePipeline.normalizeForIntake(original)
                    }
                }.value
                callback(prepared)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}
