import AVFoundation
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
    @State private var showingCameraDenied = false
    @State private var showingLibrary = false
    @State private var photoSelection = PhotoSelection()
    @State private var showingCloudConsent = false
    @State private var pendingExtractionAfterConsent = false
    @State var extractedJSON: String = ""
    @State var isLoading = false
    @State var error: String? = nil
    @State var notice: String? = nil
    @State private var selection = CropGeometry.whole
    @State private var showingExport = false
    @State private var confirmingReset = false
    @State private var didCopy = false
    @State var scanSession = ScanSessionController()
    @Environment(\.dynamicTypeSize) private var typeSize

    private var hasResult: Bool { !extractedJSON.isEmpty }
    private var screenTitle: String {
        if isLoading { return L10n.t("action.extracting") }
        if hasResult { return L10n.t("result.title") }
        return L10n.t(image == nil ? "app.name" : "action.crop")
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
            GeometryReader { proxy in
                let wide = proxy.size.width >= 720 && !typeSize.isAccessibilitySize
                if isLoading {
                    waiting(height: proxy.size.height)
                } else if let image {
                    if hasResult {
                        reader(image: cropped ?? image, wide: wide)
                    } else {
                        editor(image: image, size: proxy.size, wide: wide)
                    }
                } else {
                    start(size: proxy.size, wide: wide)
                }
            }
            .id(appLanguage)
            .background(Theme.paper.ignoresSafeArea())
            .navigationTitle(screenTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isLoading {
                    if image != nil {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { confirmingReset = true } label: {
                                Label(L10n.t("scan.new"), systemImage: "plus")
                            }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                if hasResult || prepareCrop() { showingExport = true }
                            } label: {
                                Label(L10n.t("export.title"), systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) { settings }
                }
            }
            .confirmationDialog(L10n.t("scan.discard"), isPresented: $confirmingReset, titleVisibility: .visible) {
                Button(L10n.t("scan.new"), role: .destructive) { replaceDocument(nil) }
                Button(L10n.t("action.cancel"), role: .cancel) {}
            }
            .sheet(isPresented: $showingCamera) {
                ImagePicker(sourceType: .camera, onImage: photoSelection.handler(receivePhoto))
            }
            .sheet(isPresented: $showingLibrary) {
                ImagePicker(sourceType: .photoLibrary, onImage: photoSelection.handler(receivePhoto))
            }
            .sheet(isPresented: $showingCloudConsent, onDismiss: {
                pendingExtractionAfterConsent = false
            }) { cloudConsentSheet }
            .sheet(isPresented: $showingExport) {
                NavigationStack {
                    ExportPanel(json: extractedJSON, image: cropped ?? image, notice: notice)
                        .background(Theme.paper)
                        .navigationTitle(L10n.t("export.title"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L10n.t("action.close")) { showingExport = false }
                            }
                        }
                }
                .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            }
            .onAppear {
                #if DEBUG
                if image == nil,
                   UserDefaults.standard.string(forKey: "SCAN_SAMPLE_STATE") == "camera_denied" {
                    showingCameraDenied = true
                }
                if image == nil,
                   let path = UserDefaults.standard.string(forKey: "SCAN_SAMPLE_IMAGE"),
                   let sample = DocumentImagePipeline.loadDownsampledImage(from: URL(fileURLWithPath: path)) {
                    replaceDocument(sample)
                    // Preview slow and failure states without making a network request.
                    let options = UserDefaults.standard
                    if let file = options.string(forKey: "SCAN_SAMPLE_RESULT"),
                       let json = try? String(contentsOfFile: file, encoding: .utf8) {
                        extractedJSON = json
                    }
                    switch options.string(forKey: "SCAN_SAMPLE_STATE") {
                    case "waiting": isLoading = true
                    case "error": error = L10n.t("error.empty")
                    case "fallback": notice = L10n.t("notice.local_fallback")
                    case "export": showingExport = true
                    case "consent": presentCloudConsent(triggeredByExtraction: false)
                    default: break
                    }
                }
                #endif
            }
        }
        .tint(Theme.ink)
    }

    private var settings: some View {
        Menu {
            Picker(L10n.t("language.title"), selection: $appLanguage) {
                Text(L10n.t("language.system")).tag(L10n.Language.system.rawValue)
                Text(L10n.t("language.name.es")).tag(L10n.Language.es.rawValue)
                Text(L10n.t("language.name.en")).tag(L10n.Language.en.rawValue)
                Text(L10n.t("language.name.fr")).tag(L10n.Language.fr.rawValue)
            }
            Section(cloudModeTitle) {
                Button { presentCloudConsent(triggeredByExtraction: false) } label: {
                    Label(L10n.t("privacy.change"), systemImage: "hand.raised")
                }
            }
        } label: {
            Label(L10n.t("settings.title"), systemImage: "gearshape")
        }
    }

    private func start(size: CGSize, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 44)) : AnyLayout(VStackLayout(spacing: 34))
        return ScrollView {
            layout {
                PlaceholderCard()
                VStack(spacing: 12) {
                    if let error { failure(error) }
                    if showingCameraDenied {
                        VStack(spacing: 10) {
                            failure(L10n.t("camera.denied"))
                            Button {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                Label(L10n.t("camera.open_settings"), systemImage: "gear")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(SecondarySoftButtonStyle())
                        }
                    }
                    if isCameraAvailable {
                        Button { openPicker(camera: true) } label: {
                            Label(L10n.t("start.camera"), systemImage: "camera.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PrimaryFillButtonStyle())
                        library.buttonStyle(SecondarySoftButtonStyle())
                    } else {
                        library.buttonStyle(PrimaryFillButtonStyle())
                        Text(L10n.t("camera.unavailable"))
                            .font(.footnote)
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: 360)
            }
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var library: some View {
        Button { openPicker(camera: false) } label: {
            Label(L10n.t("start.library"), systemImage: "photo.on.rectangle")
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func editor(image: UIImage, size: CGSize, wide: Bool) -> some View {
        let cropper = CropperView(image: image, selection: $selection)
        if wide {
            HStack(spacing: 24) {
                cropper
                ScrollView {
                    VStack(spacing: 16) {
                        if let error { failure(error) }
                        controls
                    }.frame(minHeight: max(0, size.height - 40))
                }
                .frame(width: 310)
            }
            .padding(20)
        } else if typeSize.isAccessibilitySize || size.height < 485 || error != nil {
            ScrollView {
                VStack(spacing: 12) {
                    if let error { failure(error) }
                    cropper.frame(height: max(260, size.height * 0.52))
                    controls
                }
                .padding(16)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                cropper
                controls
            }
            .padding(16)
        }
    }

    private func failure(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout.weight(.medium))
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .scanCard()
            .onAppear { UIAccessibility.post(notification: .announcement, argument: message) }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Text(L10n.t("crop.hint"))
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { cropTools.fixedSize() }
                VStack { cropTools }
            }
            Button {
                if prepareCrop() { handleExtractTapped() }
            } label: {
                Label(L10n.t(error == nil ? "action.extract" : "action.retry"), systemImage: "text.viewfinder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryFillButtonStyle())
        }
    }

    @ViewBuilder private var cropTools: some View {
        Button { selection = CropGeometry.whole } label: {
            Label(L10n.t("action.reset"), systemImage: "arrow.counterclockwise")
                .frame(minHeight: 44)
        }
        .disabled(selection == CropGeometry.whole)
        Button { presentCloudConsent(triggeredByExtraction: false) } label: {
            Label(cloudConsent == .undecided ? L10n.t("privacy.change") : cloudModeTitle,
                  systemImage: "hand.raised")
                .frame(minHeight: 44)
        }
    }

    private func waiting(height: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large)
                    Text(L10n.t("loading.title")).font(.title2.bold())
                    Text(L10n.t("loading.hint")).foregroundStyle(Theme.muted)
                }
                .accessibilityElement(children: .combine)
                Button { cancelExtraction() } label: {
                    Text(L10n.t("action.cancel")).frame(maxWidth: 220)
                }
                .buttonStyle(SecondarySoftButtonStyle())
                .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, minHeight: height)
        }
        .onAppear { UIAccessibility.post(notification: .screenChanged, argument: L10n.t("loading.title")) }
    }

    private func reader(image: UIImage, wide: Bool) -> some View {
        let result = ResultRegexFormatter.present(from: extractedJSON)
        return ScanReader(result: result, image: image, wide: wide, notice: notice)
            .safeAreaInset(edge: .bottom) {
                Button {
                    UIPasteboard.general.string = ExportSnapshot.formatExportText(result.plainText, notice: notice, unreadMark: L10n.t("table.cell.unread"))
                    didCopy = true
                    UIAccessibility.post(notification: .announcement, argument: L10n.t("result.copied"))
                } label: {
                    Label(L10n.t(didCopy ? "result.copied" : "action.copy"),
                          systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PrimaryFillButtonStyle())
                .frame(maxWidth: 480)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
            .task(id: didCopy) {
                guard didCopy else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { didCopy = false }
            }
            .onAppear {
                UIAccessibility.post(notification: .screenChanged, argument: notice ?? L10n.t("result.title"))
            }
    }

    private var cloudConsentSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.t("privacy.sheet.title"))
                        .font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(L10n.t("privacy.sheet.subtitle")).foregroundStyle(Theme.muted)
                    Text(L10n.t("privacy.sheet.consent_title")).font(.headline)
                    ForEach(["data", "provider"], id: \.self) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.t("privacy.sheet.\(section)_title"))
                                .font(.headline).accessibilityAddTraits(.isHeader)
                            Text(L10n.t("privacy.sheet.\(section)_body"))
                        }
                    }
                    Text(L10n.t("privacy.sheet.policy_note")).foregroundStyle(Theme.muted)
                    Link(destination: PrivacyDisclosure.policyURL) {
                        Text(L10n.t("privacy.sheet.policy_link"))
                            .underline().frame(minHeight: 44)
                    }
                    Text(L10n.t("privacy.sheet.consent_note")).font(.callout.weight(.medium))
                    Button {
                        setCloudConsent(.cloudAllowed)
                        dismissCloudConsentAndContinueIfNeeded()
                    } label: {
                        Text(L10n.t("privacy.sheet.allow")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryFillButtonStyle())
                    Button {
                        setCloudConsent(.localOnly)
                        dismissCloudConsentAndContinueIfNeeded()
                    } label: {
                        Text(L10n.t("privacy.sheet.local")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(SecondarySoftButtonStyle())
                }
                .padding(20)
                .frame(maxWidth: 660)
            }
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
    }

    private func openPicker(camera: Bool) {
        photoSelection.invalidate()
        error = nil
        showingCameraDenied = false
        guard camera else {
            showingLibrary = true
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted:
            showingCameraDenied = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor in
                    if granted {
                        showingCamera = true
                    } else {
                        showingCameraDenied = true
                    }
                }
            }
        case .authorized:
            showingCamera = true
        @unknown default:
            showingCamera = true
        }
    }

    private func receivePhoto(_ document: UIImage?) {
        guard let document else {
            error = L10n.t("error.api.invalid_image")
            return
        }
        replaceDocument(document)
    }

    private func replaceDocument(_ document: UIImage?) {
        photoSelection.invalidate()
        cancelExtraction()
        Task { await ExportArtifactStore.shared.purgeAllTemporaryFiles() }
        selection = CropGeometry.whole
        image = document
        cropped = nil
        extractedJSON = ""
        error = nil
        notice = nil
        showingCameraDenied = false
        didCopy = false
    }

    private func prepareCrop() -> Bool {
        guard let image, let output = CropGeometry.crop(image, selection: selection) else {
            error = L10n.t("error.api.invalid_image")
            return false
        }
        cropped = output
        return true
    }

    private func handleExtractTapped() {
        guard cropped != nil, !isLoading else { return }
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
