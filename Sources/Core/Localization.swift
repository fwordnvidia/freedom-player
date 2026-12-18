import Foundation

/// App interface language preference (`System` / `简体中文` / `English`).
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("跟随系统", "System")
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

/// Lightweight bilingual helper (`简体中文` + `English`) supporting runtime switching without app restart.
enum L10n {
    static let storageKey = "app.language"
    static var override: AppLanguage?

    static var currentPreference: AppLanguage {
        get {
            guard let raw = UserDefaults.standard.string(forKey: storageKey),
                  let lang = AppLanguage(rawValue: raw) else {
                return .system
            }
            return lang
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: storageKey)
        }
    }

    static var isEnglish: Bool {
        let pref = override ?? currentPreference
        switch pref {
        case .en:
            return true
        case .zhHans:
            return false
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? ""
            if preferred.isEmpty { return false }
            return !preferred.hasPrefix("zh")
        }
    }

    @inline(__always)
    static func t(_ zh: String, _ en: String) -> String {
        isEnglish ? en : zh
    }
}
