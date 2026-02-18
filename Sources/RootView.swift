import SwiftUI

struct RootView: View {
    @State private var image: UIImage?
    @State private var cropped: UIImage?
    @State private var showingCamera = false
    @State private var showingLibrary = false
    @State private var extractedJSON: String = ""
    @State private var isLoading = false
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text(L10n.t("app.name"))
                    .font(.system(size: 28, weight: .bold))

                if let display = cropped ?? image {
                    CropperView(image: display, onCrop: { result in
                        cropped = result
                    })
                    .frame(height: 340)
                    .padding(.horizontal, 16)
                } else {
                    PlaceholderCard()
                        .frame(height: 240)
                        .padding(.horizontal, 16)
                }

                HStack(spacing: 12) {
                    Button {
                        showingCamera = true
                    } label: {
                        Label(L10n.t("action.camera"), systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        showingLibrary = true
                    } label: {
                        Label(L10n.t("action.library"), systemImage: "photo")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 16)

                Button {
                    Task { await extract() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else {
                        Text(L10n.t("action.extract"))
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.borderedProminent)
                .padding(.horizontal, 16)
                .disabled((cropped ?? image) == nil)

                ExportPanel(json: extractedJSON, image: cropped ?? image)
                    .padding(.horizontal, 16)

                if let error {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.footnote)
                        .padding(.horizontal, 16)
                }

                Spacer()
            }
            .padding(.top, 20)
            .scanScreen()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingCamera) {
                ImagePicker(sourceType: .camera) { img in
                    image = img
                    cropped = nil
                }
            }
            .sheet(isPresented: $showingLibrary) {
                ImagePicker(sourceType: .photoLibrary) { img in
                    image = img
                    cropped = nil
                }
            }
        }
    }
}

#Preview {
    RootView()
}
