import Foundation

/// Looks up the app's text in the language macOS chose for it. The Traditional Chinese
/// text is the key, and is what shows when no translation is found. `%@` marks where
/// each argument goes; a translation may reorder them with `%1$@`, `%2$@`. A percent sign is
/// written `%%` in keys and translations alike, so the text always goes through `String(format:)`;
/// `Scripts/l10n.py check` reports a lone `%`.
/// A key may end in `##context` where the same Chinese needs different translations;
/// the context is dropped when no translation is found.
func L(_ key: String, _ args: Any...) -> String {
    let fallback = key.range(of: "##").map { String(key[..<$0.lowerBound]) } ?? key
    let format = AppLanguage.bundle.localizedString(forKey: key, value: fallback, table: nil)
    guard format.contains("%") else { return format }
    return String(format: format, arguments: args.map { String(describing: $0) as NSString })
}

/// The translation of a format for `String(format:)`, which may hold `%d` and `%.1f` as well as `%@`.
func LFormat(_ key: String) -> String {
    let fallback = key.range(of: "##").map { String(key[..<$0.lowerBound]) } ?? key
    return AppLanguage.bundle.localizedString(forKey: key, value: fallback, table: nil)
}

/// The language the app shows: the one macOS chose for it, or one picked in the settings.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, ja, zhHant = "zh-Hant"

    var id: String { rawValue }

    /// Each language in its own words, so it can be found whatever the app shows now.
    var title: String {
        switch self {
        case .system: L("跟隨系統")
        case .en: "English"
        case .ja: "日本語"
        case .zhHant: "繁體中文"
        }
    }

    private static let key = "appLanguage"

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: key).flatMap(AppLanguage.init) ?? .system
    }

    /// Where the text comes from. Read from any thread; changed only on the main thread, rarely.
    nonisolated(unsafe) private(set) static var bundle: Bundle = bundle(for: current)

    private static func bundle(for language: AppLanguage) -> Bundle {
        var name = language.rawValue
        if language == .system {
            // Bundle.main keeps the language the app started in, which may be one picked here
            // earlier: the languages asked for now (for this app in System Settings, else for
            // the Mac) say which to follow.
            let wanted = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
            guard let best = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: wanted).first
            else { return .main }
            name = best
        }
        guard let path = Bundle.main.path(forResource: name, ofType: "lproj"),
              let bundle = Bundle(path: path)
        else { return .main }
        return bundle
    }

    /// Shows the app in this language from now on. The app's own text changes at once; what
    /// macOS draws itself, such as standard buttons, follows the next time the app starts.
    static func choose(_ language: AppLanguage) {
        if language == .system {
            // Only what was set here: a language picked for the app in System Settings stays.
            if UserDefaults.standard.string(forKey: key) != nil {
                UserDefaults.standard.removeObject(forKey: key)
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            }
        } else {
            UserDefaults.standard.set(language.rawValue, forKey: key)
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
        bundle = bundle(for: language)
    }
}
