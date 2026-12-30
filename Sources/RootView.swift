import SwiftUI
import UIKit

private enum CloudConsent: String {
    case undecided
    case cloudAllowed
    case localOnly
}

private enum PrivacyDisclosure {
    static let version = 3
    static let policyURL = URL(string: "https://scanmeia.vercel.app/privacy")!
}

struct RootView: View {
    @AppStorage("app.language") private var appLanguage = L10n.Language.system.rawValue
    @AppStorage("privacy.cloudConsent") private var cloudConsentRaw = CloudConsent.undecided.rawValue
    @AppStorage("privacy.cloudConsent.version") private var cloudConsentVersion = 0

    @State var image: UIImage?
    @State var cropped: UIImage?
    @State private var showingCamera = false
    @State private var showingLibrary = false
    @State private var showingCloudConsent = false
    @State private var pendingExtractionAfterConsent = false
    @State var extractedJSON: String = ""
    @State var isLoading = false
    @State var error: String? = nil
    @State var notice: String? = nil
    @State private var didCopyResult = false
    @State private var showContent = false
    @State var scanSession = ScanSessionController()

    private var selectedImage: UIImage? { cropped ?? image }
    private var hasResult: Bool {
        !extractedJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var presentedResult: PresentedScanResult {
        ResultRegexFormatter.present(from: extractedJSON)
    }
    private var isCameraAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }
    private var cloudConsent: CloudConsent {
        guard cloudConsentVersion >= PrivacyDisclosure.version else {
            return .undecided
        }
        return CloudConsent(rawValue: cloudConsentRaw) ?? .undecided
    }
    private var isCloudProcessingEnabled: Bool {
        cloudConsent == .cloudAllowed
    }
    private var cloudModeTitle: String {
        switch cloudConsent {
        case .cloudAllowed:
            return L10n.t("privacy.mode.cloud")
        case .localOnly:
            return L10n.t("privacy.mode.local")
        case .undecided:
            return L10n.t("privacy.mode.unknown")
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        heroCard
                            .stagedEntrance(showContent, index: 0)
                        stageStrip
                            .stagedEntrance(showContent, index: 1)
                        previewCard
                            .stagedEntrance(showContent, index: 2)
                        sourceActions
                            .stagedEntrance(showContent, index: 3)
                        extractAction
                            .stagedEntrance(showContent, index: 4)

                        if let notice {
                            messageCard(notice, systemImage: "iphone")
                                .transition(.opacity)
                        }

                        if hasResult {
                            resultCard
                                .transition(
                                    .asymmetric(
                                        insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .opacity
                                    )
                                )
                        }

                        ExportPanel(json: extractedJSON, image: selectedImage)
                            .stagedEntrance(showContent, index: 5)

                        if let error {
                            messageCard(error, systemImage: "exclamationmark.triangle.fill")
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 26)
                }
                .id("localized-content-\(appLanguage)")

                if isLoading {
                    loadingOverlay
                        .transition(.opacity)
                }

                if didCopyResult {
                    copyToast
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .scanScreen()
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingCamera) {
                ImagePicker(sourceType: .camera) { img in
                    applyNewImage(img)
                }
            }
            .sheet(isPresented: $showingLibrary) {
                ImagePicker(sourceType: .photoLibrary) { img in
                    applyNewImage(img)
                }
            }
            .sheet(isPresented: $showingCloudConsent) {
                cloudConsentSheet
            }
            .onAppear {
                showContent = true
                L10n.setPreferredLanguage(appLanguage)
                #if DEBUG
                if image == nil,
                   let path = UserDefaults.standard.string(forKey: "SCAN_SAMPLE_IMAGE"),
                   let sample = DocumentImagePipeline.loadDownsampledImage(from: URL(fileURLWithPath: path)) {
                    applyNewImage(sample)
                }
                #endif
            }
            .onChange(of: appLanguage) { _, newValue in
                L10n.setPreferredLanguage(newValue)
            }
            .animation(AppMotion.quickSpring, value: didCopyResult)
            .animation(AppMotion.softSpring, value: hasResult)
            .animation(AppMotion.quickSpring, value: isLoading)
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if UIImage(named: "AppWordmark") != nil {
                Image("AppWordmark")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 64)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(L10n.t("app.name"))
                    .font(.system(size: 28, weight: .black, design: .default))
                    .foregroundStyle(Theme.ink)
            }

            HStack(spacing: 10) {
                Text(L10n.t("language.title"))
                    .font(.system(size: 12, weight: .semibold, design: .default))
                    .foregroundStyle(Theme.muted)

                Spacer(minLength: 8)

                Picker(L10n.t("language.title"), selection: $appLanguage) {
                    Text(L10n.t("language.system")).tag(L10n.Language.system.rawValue)
                    Text(L10n.t("language.option.es")).tag(L10n.Language.es.rawValue)
                    Text(L10n.t("language.option.en")).tag(L10n.Language.en.rawValue)
                    Text(L10n.t("language.option.fr")).tag(L10n.Language.fr.rawValue)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 250)
            }

            HStack(spacing: 10) {
                Text(L10n.t("privacy.mode.label"))
                    .font(.system(size: 12, weight: .semibold, design: .default))
                    .foregroundStyle(Theme.muted)

                Spacer(minLength: 8)

                Text(cloudModeTitle)
                    .font(.system(size: 12, weight: .semibold, design: .default))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.9))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Theme.border, lineWidth: 1)
                    )

                Button(L10n.t("privacy.change")) {
                    presentCloudConsent(triggeredByExtraction: false)
                }
                .buttonStyle(SecondarySoftButtonStyle())
            }

            if cloudConsent == .undecided {
                Text(L10n.t("privacy.mode.required"))
                    .font(.system(size: 11, weight: .semibold, design: .default))
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scanCard(cornerRadius: 26)
    }

    private var stageStrip: some View {
        HStack(spacing: 8) {
            stageItem(title: L10n.t("stage.capture"), isActive: true)
            stageItem(title: L10n.t("stage.crop"), isActive: selectedImage != nil)
            stageItem(title: L10n.t("stage.extract"), isActive: isLoading || hasResult)
            stageItem(title: L10n.t("stage.export"), isActive: hasResult)
        }
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if selectedImage != nil {
                HStack {
                    Spacer()
                    Button {
                        resetFlow()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(SecondarySoftButtonStyle())
                    .accessibilityLabel(L10n.t("action.reset"))
                }
            }

            ZStack {
                if let display = selectedImage {
                    CropperView(image: display) { result in
                        cancelExtraction()
                        Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
                        cropped = result
                    }
                    .frame(height: 360)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else {
                    PlaceholderCard()
                        .frame(height: 260)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isCameraAvailable {
                                showingCamera = true
                            } else {
                                showingLibrary = true
                            }
                        }
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            .animation(AppMotion.softSpring, value: selectedImage != nil)
        }
        .padding(16)
        .scanCard(cornerRadius: 24)
    }

    private var sourceActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    showingCamera = true
                } label: {
                    Label(L10n.t("action.camera"), systemImage: "camera.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondarySoftButtonStyle())
                .disabled(!isCameraAvailable)
                .opacity(isCameraAvailable ? 1 : 0.45)

                Button {
                    showingLibrary = true
                } label: {
                    Label(L10n.t("action.library"), systemImage: "photo.on.rectangle.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondarySoftButtonStyle())
            }

            if !isCameraAvailable {
                Text(L10n.t("camera.unavailable"))
                    .font(.system(.caption, design: .default))
                    .foregroundStyle(Theme.muted)
            }
        }
    }

    private var extractAction: some View {
        Button {
            handleExtractTapped()
        } label: {
            HStack(spacing: 10) {
                if isLoading {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 17, weight: .semibold))
                }
                Text(isLoading ? L10n.t("action.extracting") : L10n.t("action.extract"))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PrimaryFillButtonStyle())
        .disabled(selectedImage == nil || isLoading)
        .opacity(selectedImage == nil ? 0.55 : 1)
    }

    private var cloudConsentSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.t("privacy.sheet.title"))
                    .font(.system(size: 22, weight: .bold, design: .default))

                Text(L10n.t("privacy.sheet.subtitle"))
                    .font(.system(.subheadline, design: .default))
                    .foregroundStyle(Theme.muted)

                Text(L10n.t("privacy.sheet.consent_title"))
                    .font(.system(.headline, design: .default).weight(.semibold))

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("privacy.sheet.data_title"))
                        .font(.system(.headline, design: .default).weight(.semibold))
                    Text(L10n.t("privacy.sheet.data_body"))
                        .font(.system(.footnote, design: .default))
                        .foregroundStyle(Theme.muted)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("privacy.sheet.provider_title"))
                        .font(.system(.headline, design: .default).weight(.semibold))
                    Text(L10n.t("privacy.sheet.provider_body"))
                        .font(.system(.footnote, design: .default))
                        .foregroundStyle(Theme.muted)
                }

                Text(L10n.t("privacy.sheet.policy_note"))
                    .font(.system(.footnote, design: .default))
                    .foregroundStyle(Theme.muted)
                    .padding(.top, 4)

                Link(L10n.t("privacy.sheet.policy_link"), destination: PrivacyDisclosure.policyURL)
                    .font(.system(.footnote, design: .default).weight(.semibold))
                    .underline()

                Text(L10n.t("privacy.sheet.consent_note"))
                    .font(.system(size: 12, weight: .semibold, design: .default))
                    .foregroundStyle(Theme.ink)

                Spacer(minLength: 10)

                Button {
                    setCloudConsent(.cloudAllowed)
                    dismissCloudConsentAndContinueIfNeeded()
                } label: {
                    Text(L10n.t("privacy.sheet.allow"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryFillButtonStyle())

                Button {
                    setCloudConsent(.localOnly)
                    dismissCloudConsentAndContinueIfNeeded()
                } label: {
                    Text(L10n.t("privacy.sheet.local"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(SecondarySoftButtonStyle())
            }
            .padding(18)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.t("privacy.cancel")) {
                        pendingExtractionAfterConsent = false
                        showingCloudConsent = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var resultCard: some View {
        let fields = presentedResult.fields

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("result.title"))
                        .font(.system(.headline, design: .default).weight(.semibold))
                    Text("\(fields.count) \(L10n.t("result.items"))")
                        .font(.system(.caption, design: .default))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = presentedResult.copyText
                    showCopyToast()
                } label: {
                    Label(L10n.t("action.copy"), systemImage: "doc.on.doc")
                }
                .buttonStyle(SecondarySoftButtonStyle())
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(fields) { field in
                        resultRow(field)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 160, maxHeight: 260)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Theme.border, lineWidth: 1)
            )
        }
        .padding(16)
        .scanCard(cornerRadius: 22)
    }

    private func resultRow(_ field: PresentedResultField) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(field.label.uppercased())
                .font(.system(size: 11, weight: .semibold, design: .default))
                .tracking(0.6)
                .foregroundStyle(Theme.muted)
            Text(field.value)
                .font(.system(size: 14, weight: .semibold, design: .default))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.82))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private func messageCard(_ message: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(Theme.ink)
            Text(message)
                .font(.system(.footnote, design: .default))
                .foregroundStyle(Theme.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private var copyToast: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.white)
            Text(L10n.t("result.copied"))
                .font(.system(.subheadline, design: .default).weight(.semibold))
                .foregroundStyle(Color.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.8), in: Capsule())
    }

    private func showCopyToast() {
        withAnimation {
            didCopyResult = true
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            await MainActor.run {
                withAnimation {
                    didCopyResult = false
                }
            }
        }
    }

    private var loadingOverlay: some View {
        ZStack {
            Color.black.opacity(0.18)
                .ignoresSafeArea()

            VStack(spacing: 12) {
                ProgressView()
                    .scaleEffect(1.25)
                Text(L10n.t("loading.title"))
                    .font(.system(.headline, design: .default).weight(.semibold))
                Button(cancelExtractionTitle) {
                    cancelExtraction()
                }
                .buttonStyle(SecondarySoftButtonStyle())
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 22)
            .scanCard(cornerRadius: 20)
        }
    }

    private func stageItem(title: String, isActive: Bool) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold, design: .default))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .foregroundStyle(isActive ? Theme.accentStrong : Theme.muted)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? Color.white : Color.white.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isActive ? Color.black.opacity(0.24) : Theme.border, lineWidth: 1)
            )
            .animation(AppMotion.quickSpring, value: isActive)
    }

    private func applyNewImage(_ newImage: UIImage) {
        cancelExtraction()
        Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
        let prepared = DocumentImagePipeline.normalizeForIntake(newImage) ?? newImage
        withAnimation(AppMotion.quickSpring) {
            image = prepared
            cropped = nil
            extractedJSON = ""
            error = nil
            notice = nil
        }
    }

    private func resetFlow() {
        cancelExtraction()
        Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
        withAnimation(AppMotion.quickSpring) {
            image = nil
            cropped = nil
            extractedJSON = ""
            error = nil
            notice = nil
        }
    }

    private func handleExtractTapped() {
        guard selectedImage != nil, !isLoading else { return }
        switch cloudConsent {
        case .cloudAllowed:
            startExtraction(allowCloud: true)
        case .localOnly:
            startExtraction(allowCloud: false)
        case .undecided:
            presentCloudConsent(triggeredByExtraction: true)
        }
    }

    private func presentCloudConsent(triggeredByExtraction: Bool) {
        pendingExtractionAfterConsent = triggeredByExtraction
        showingCloudConsent = true
    }

    private func dismissCloudConsentAndContinueIfNeeded() {
        let shouldContinue = pendingExtractionAfterConsent
        pendingExtractionAfterConsent = false
        showingCloudConsent = false

        guard shouldContinue else { return }
        startExtraction(allowCloud: isCloudProcessingEnabled)
    }

    private func setCloudConsent(_ consent: CloudConsent) {
        cloudConsentRaw = consent.rawValue
        cloudConsentVersion = PrivacyDisclosure.version
    }
}

#Preview {
    RootView()
}
