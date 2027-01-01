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
        localizedBundle.localizedString(forKey: key, value: nil, table: "Localizable")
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

    static var resolvedLanguageCode: String {
        explicitLanguageCode ?? systemLanguageCode ?? "en"
    }
}
