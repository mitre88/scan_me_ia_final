import SwiftUI

struct RootView: View {
    @State private var image: UIImage?
    @State private var cropped: UIImage?
    @State private var showingCamera = false
    @State private var showingLibrary = false
    @State private var extractedJSON: String = ""
    @State private var isLoading = false
    @State private var error: String? = nil
    @State private var extractGlow = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Title with neon glow
                    Text(L10n.t("app.name"))
                        .font(.system(size: 30, weight: .black, design: .monospaced))
                        .foregroundStyle(Theme.cyan)
                        .neonGlow(Theme.cyan, radius: 8)
                        .padding(.top, 8)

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

                    // Action buttons
                    HStack(spacing: 12) {
                        NeonButton(
                            title: L10n.t("action.camera"),
                            icon: "camera.fill",
                            color: Theme.cyan
                        ) {
                            showingCamera = true
                        }

                        NeonButton(
                            title: L10n.t("action.library"),
                            icon: "photo.fill",
                            color: Theme.purple
                        ) {
                            showingLibrary = true
                        }
                    }
                    .padding(.horizontal, 16)

                    // Extract button
                    Button {
                        Task { await extract() }
                    } label: {
                        HStack(spacing: 8) {
                            if isLoading {
                                ProgressView()
                                    .tint(Theme.bg)
                            } else {
                                Image(systemName: "wand.and.stars")
                                Text(L10n.t("action.extract"))
                                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Theme.neonGreen)
                        .foregroundStyle(Theme.bg)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .neonGlow(Theme.neonGreen, radius: extractGlow ? 12 : 4)
                    }
                    .padding(.horizontal, 16)
                    .disabled((cropped ?? image) == nil)
                    .opacity((cropped ?? image) == nil ? 0.4 : 1)

                    ExportPanel(json: extractedJSON, image: cropped ?? image)
                        .padding(.horizontal, 16)

                    if let error {
                        Text(error)
                            .foregroundStyle(.red)
                            .font(.system(.footnote, design: .monospaced))
                            .padding(.horizontal, 16)
                            .neonGlow(.red, radius: 4)
                    }
                }
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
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
            .onAppear {
                withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                    extractGlow = true
                }
            }
        }
    }
}

// MARK: - Neon outlined button
struct NeonButton: View {
    let title: String
    let icon: String
    var color: Color = Theme.cyan
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(color)
                .background(color.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(color.opacity(0.7), lineWidth: 1)
                }
        }
        .neonGlow(color, radius: 4)
    }
}

#Preview {
    RootView()
}
