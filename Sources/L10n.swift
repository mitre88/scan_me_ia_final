import Foundation

enum L10n {
    enum Language: String, CaseIterable, Identifiable {
        case system
        case es
        case en
        case fr

        var id: String { rawValue }
    }

    private static let languagePreferenceKey = "app.language"

    static func t(_ key: String) -> String {
        let bundle = localizedBundle
        let localized = bundle.localizedString(forKey: key, value: nil, table: "Localizable")
        if localized != key {
            return localized
        }
        return fallbackEnglish[key] ?? key
    }

    static func setPreferredLanguage(_ rawValue: String) {
        UserDefaults.standard.set(rawValue, forKey: languagePreferenceKey)
    }

    static var preferredLanguage: Language {
        let rawValue = UserDefaults.standard.string(forKey: languagePreferenceKey) ?? Language.system.rawValue
        return Language(rawValue: rawValue) ?? .system
    }

    static var recognitionLanguages: [String] {
        switch resolvedLanguageCode {
        case "es":
            return ["es-ES", "en-US"]
        case "fr":
            return ["fr-FR", "en-US"]
        default:
            return ["en-US", "es-ES"]
        }
    }

    private static var localizedBundle: Bundle {
        guard let code = explicitLanguageCode ?? systemLanguageCode,
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return Bundle.main
        }
        return bundle
    }

    private static var explicitLanguageCode: String? {
        switch preferredLanguage {
        case .system:
            return nil
        case .es:
            return "es"
        case .en:
            return "en"
        case .fr:
            return "fr"
        }
    }

    private static var systemLanguageCode: String? {
        Locale.preferredLanguages.first?
            .split(separator: "-")
            .first
            .map(String.init)
    }

    private static var resolvedLanguageCode: String {
        explicitLanguageCode ?? systemLanguageCode ?? "en"
    }

    private static let fallbackEnglish: [String: String] = [
        "app.name": "Scan Me IA",
        "language.title": "App language",
        "language.system": "System",
        "language.option.es": "ES",
        "language.option.en": "EN",
        "language.option.fr": "FR",
        "privacy.mode.label": "AI processing",
        "privacy.mode.cloud": "Cloud AI",
        "privacy.mode.local": "Local only",
        "privacy.mode.unknown": "Not selected",
        "privacy.mode.required": "Choose privacy mode before first cloud scan.",
        "privacy.change": "Privacy",
        "privacy.sheet.title": "Cloud processing and your data",
        "privacy.sheet.subtitle": "Before cloud scanning, choose how your documents will be processed.",
        "privacy.sheet.consent_title": "Consent required",
        "privacy.sheet.data_title": "Data sent",
        "privacy.sheet.data_body": "If enabled, the selected document image and extracted text may be sent for analysis.",
        "privacy.sheet.provider_title": "Service provider",
        "privacy.sheet.provider_body": "Data is sent to our backend on Supabase and processed by Moonshot AI services.",
        "privacy.sheet.policy_note": "Cloud mode is optional. Local mode keeps processing on-device.",
        "privacy.sheet.consent_note": "By tapping Allow, you consent to sending this document for cloud extraction.",
        "privacy.sheet.allow": "Allow and continue",
        "privacy.sheet.local": "Continue local only",
        "privacy.cancel": "Not now",
        "stage.capture": "Capture",
        "stage.crop": "Crop",
        "stage.extract": "Scan",
        "stage.export": "Export",
        "placeholder": "Capture a document",
        "placeholder.hint": "Use Camera or Library to start",
        "action.camera": "Camera",
        "action.library": "Library",
        "action.crop": "Crop",
        "action.extract": "Scan",
        "action.extracting": "Scanning...",
        "action.copy": "Copy",
        "action.reset": "Reset",
        "camera.unavailable": "Camera is unavailable on this device.",
        "loading.title": "Analyzing document",
        "result.title": "Extraction Result",
        "result.items": "items detected",
        "result.copied": "Result copied",
        "result.field.document_type": "Document type",
        "result.field.language": "Language",
        "result.field.full_name": "Full name",
        "result.field.id_number": "ID number",
        "result.field.date": "Date",
        "result.field.address": "Address",
        "result.field.email": "Email",
        "result.field.phone": "Phone",
        "result.field.notes": "Notes",
        "result.field.raw_text": "Detected text",
        "result.field.text": "Text",
        "result.value.document_type.invoice": "Invoice",
        "result.value.document_type.receipt": "Receipt",
        "result.value.document_type.identity": "Identity document",
        "result.value.document_type.unknown": "Unknown",
        "export.title": "Export",
        "export.ready": "Files ready to share",
        "export.empty": "Extract data to enable export",
        "export.pdf": "PDF",
        "export.png": "PNG",
        "export.json": "JSON",
        "export.txt": "TXT",
        "error.timeout": "The extraction timed out. Please try again.",
        "error.network": "Connection issue. Please verify your internet and try again.",
        "error.empty": "No readable text was detected in this image.",
        "error.generic": "Could not complete extraction. Please try again.",
        "error.api.invalid_image": "The selected image could not be processed.",
        "error.api.invalid_response": "Invalid response from the AI server.",
        "error.api.server_prefix": "API Error",
        "error.api.empty_output": "No useful content was detected to extract."
    ]
}
