import Foundation

enum AppInterfaceLanguage: String, CaseIterable, Codable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case japanese = "ja"
    case korean = "ko"

    static let preferenceKey = "appInterfaceLanguage"

    var displayName: String {
        switch self {
        case .system:
            return L10n.tr("language.system")
        case .english:
            return "English"
        case .simplifiedChinese:
            return "简体中文"
        case .japanese:
            return "日本語"
        case .korean:
            return "한국어"
        }
    }
}

extension Notification.Name {
    static let appInterfaceLanguageDidChange = Notification.Name("LocalVox.AppInterfaceLanguageDidChange")
}

func resolveLanguageCode(
    for selection: AppInterfaceLanguage,
    preferredLanguages: [String] = Locale.preferredLanguages
) -> String {
    switch selection {
    case .english:
        return AppInterfaceLanguage.english.rawValue
    case .simplifiedChinese:
        return AppInterfaceLanguage.simplifiedChinese.rawValue
    case .japanese:
        return AppInterfaceLanguage.japanese.rawValue
    case .korean:
        return AppInterfaceLanguage.korean.rawValue
    case .system:
        for preferred in preferredLanguages {
            let normalized = preferred.replacingOccurrences(of: "_", with: "-").lowercased()
            if normalized.hasPrefix("zh-hans")
                || normalized == "zh-cn"
                || normalized == "zh-sg"
                || normalized == "zh" {
                return AppInterfaceLanguage.simplifiedChinese.rawValue
            }
            if normalized.hasPrefix("ja") {
                return AppInterfaceLanguage.japanese.rawValue
            }
            if normalized.hasPrefix("ko") {
                return AppInterfaceLanguage.korean.rawValue
            }
            if normalized.hasPrefix("en") {
                return AppInterfaceLanguage.english.rawValue
            }
        }
        return AppInterfaceLanguage.english.rawValue
    }
}

final class AppLocalization {
    static let shared = AppLocalization()

    private let defaults: UserDefaults
    private let rootBundle: Bundle
    private let lock = NSLock()
    private var cachedBundles: [String: Bundle] = [:]

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        self.defaults = defaults
        self.rootBundle = bundle
    }

    var selectedLanguage: AppInterfaceLanguage {
        get {
            guard let rawValue = defaults.string(forKey: AppInterfaceLanguage.preferenceKey),
                  let language = AppInterfaceLanguage(rawValue: rawValue) else {
                return .system
            }
            return language
        }
        set {
            defaults.set(newValue.rawValue, forKey: AppInterfaceLanguage.preferenceKey)
            NotificationCenter.default.post(name: .appInterfaceLanguageDidChange, object: self)
        }
    }

    var resolvedLanguageCode: String {
        resolveLanguageCode(for: selectedLanguage)
    }

    func bundle(for languageCode: String? = nil) -> Bundle {
        let code = languageCode ?? resolvedLanguageCode
        lock.lock()
        if let cached = cachedBundles[code] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let resolvedBundle: Bundle
        if let path = rootBundle.path(forResource: code, ofType: "lproj"),
           let localizedBundle = Bundle(path: path) {
            resolvedBundle = localizedBundle
        } else if code != AppInterfaceLanguage.english.rawValue,
                  let enPath = rootBundle.path(forResource: AppInterfaceLanguage.english.rawValue, ofType: "lproj"),
                  let enBundle = Bundle(path: enPath) {
            resolvedBundle = enBundle
        } else {
            resolvedBundle = rootBundle
        }

        lock.lock()
        cachedBundles[code] = resolvedBundle
        lock.unlock()
        return resolvedBundle
    }

    func string(_ key: String, languageCode: String? = nil) -> String {
        let missingSentinel = "__LOCALVOX_MISSING__"
        let targetBundle = bundle(for: languageCode)
        let localized = targetBundle.localizedString(forKey: key, value: missingSentinel, table: nil)
        if localized != missingSentinel {
            return localized
        }
        let fallbackBundle = bundle(for: AppInterfaceLanguage.english.rawValue)
        return fallbackBundle.localizedString(forKey: key, value: key, table: nil)
    }

    func format(_ key: String, languageCode: String? = nil, arguments: [CVarArg]) -> String {
        let formatString = string(key, languageCode: languageCode)
        let locale = Locale(identifier: languageCode ?? resolvedLanguageCode)
        return String(format: formatString, locale: locale, arguments: arguments)
    }
}

enum L10n {
    static func tr(_ key: String) -> String {
        AppLocalization.shared.string(key)
    }

    static func fmt(_ key: String, _ args: CVarArg...) -> String {
        AppLocalization.shared.format(key, arguments: args)
    }
}
