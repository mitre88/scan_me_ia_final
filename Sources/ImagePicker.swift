import SwiftUI
import UIKit

struct ImagePicker: UIViewControllerRepresentable {
    let sourceType: UIImagePickerController.SourceType
    let onImage: (UIImage) -> Void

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
                        return DocumentImagePipeline.normalizeForIntake(original) ?? original
                    }
                }.value
                if let prepared { callback(prepared) }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}
