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
            let fallbackImage = (imageURL == nil) ? (info[.originalImage] as? UIImage) : nil
            let backupImage = info[.originalImage] as? UIImage
            let callback = parent.onImage

            picker.dismiss(animated: true)

            Task.detached(priority: .userInitiated) {
                let prepared: UIImage? = autoreleasepool {
                    if let imageURL,
                       let downsampled = DocumentImagePipeline.loadDownsampledImage(from: imageURL) {
                        return downsampled
                    }
                    if let raw = fallbackImage ?? backupImage {
                        return DocumentImagePipeline.normalizeForIntake(raw) ?? raw
                    }
                    return nil
                }

                guard let prepared else { return }
                await MainActor.run {
                    callback(prepared)
                }
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            picker.dismiss(animated: true)
        }
    }
}
